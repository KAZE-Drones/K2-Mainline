// k2ai-detect: runs Creality's stock K2 Plus YOLOv5n ncnn models (from the stock firmware, /usr/lib/yolov5)
// on JPEG frames from our own camera streams. One request per stdin line: "<model> <jpeg path>".
// One JSON line per request on stdout:
//   {"model":"spaghetti","ms":812,"w":1280,"h":720,"det":[[cls,prob,x,y,w,h],...]}   boxes in image pixels
// Models:
//   spaghetti  spaghetti.param/.bin   pnnx export: input in0 fixed 640x384, out0 rows [cx,cy,w,h,obj,cls]
//                                     already decoded (sigmoid, grid and anchors are in the graph)
//   warp, zwjc yolov5n-<m>.param/.bin onnx2ncnn export: input images (any size, /32), raw outputs
//   ywjc       yolov5n-ywjc           "output" (stride 8), "353" (16), "367" (32); decoded here with the
//                                     default YOLOv5 anchors. warp/zwjc 1 class, ywjc 2 classes.
// Usage: k2ai-detect <model dir> [threads=1] [threshold=0.25]
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#include "stb_image.h"
#include "net.h"

struct Obj { float x, y, w, h, prob; int cls; };

static inline float sigm(float x) { return 1.f / (1.f + std::exp(-x)); }

static float iou(const Obj& a, const Obj& b) {
    float x1 = std::max(a.x, b.x), y1 = std::max(a.y, b.y);
    float x2 = std::min(a.x + a.w, b.x + b.w), y2 = std::min(a.y + a.h, b.y + b.h);
    float inter = std::max(0.f, x2 - x1) * std::max(0.f, y2 - y1);
    return inter / (a.w * a.h + b.w * b.h - inter + 1e-6f);
}

static std::vector<Obj> nms(std::vector<Obj> v, float thr) {
    std::sort(v.begin(), v.end(), [](const Obj& a, const Obj& b) { return a.prob > b.prob; });
    std::vector<Obj> keep;
    for (auto& o : v) {
        bool ok = true;
        for (auto& k : keep) if (k.cls == o.cls && iou(k, o) > thr) { ok = false; break; }
        if (ok) keep.push_back(o);
    }
    return keep;
}

struct Model {
    ncnn::Net net;
    bool pnnx = false;          // spaghetti style: decoded output
    int fixed_w = 0, fixed_h = 0;
};

// letterbox: scale to fit (tw x th), pad centred with 114 (YOLOv5), normalise to 0..1
static ncnn::Mat letterbox(const unsigned char* rgb, int w, int h, int tw, int th, float& scale, int& padl, int& padt) {
    scale = std::min((float)tw / w, (float)th / h);
    int nw = (int)std::round(w * scale), nh = (int)std::round(h * scale);
    ncnn::Mat in = ncnn::Mat::from_pixels_resize(rgb, ncnn::Mat::PIXEL_RGB, w, h, nw, nh);
    padl = (tw - nw) / 2; padt = (th - nh) / 2;
    ncnn::Mat out;
    ncnn::copy_make_border(in, out, padt, th - nh - padt, padl, tw - nw - padl, ncnn::BORDER_CONSTANT, 114.f);
    const float norm[3] = {1 / 255.f, 1 / 255.f, 1 / 255.f};
    out.substract_mean_normalize(0, norm);
    return out;
}

// onnx2ncnn YOLOv5 head: feat is (w = 5 + classes, h = grid cells, c = 3 anchors), raw values
static void raw_proposals(const ncnn::Mat& feat, int stride, const float* anchors, int inw, int inh,
                          float thr, std::vector<Obj>& out) {
    int gx = inw / stride, gy = inh / stride, ncls = feat.w - 5;
    for (int q = 0; q < 3; q++) {
        const ncnn::Mat f = feat.channel(q);
        for (int i = 0; i < gy; i++) for (int j = 0; j < gx; j++) {
            const float* p = f.row(i * gx + j);
            float obj = sigm(p[4]);
            if (obj < thr) continue;
            int best = 0; float bs = -1e9f;
            for (int k = 0; k < ncls; k++) if (p[5 + k] > bs) { bs = p[5 + k]; best = k; }
            float conf = obj * sigm(bs);
            if (conf < thr) continue;
            float cx = (sigm(p[0]) * 2.f - 0.5f + j) * stride, cy = (sigm(p[1]) * 2.f - 0.5f + i) * stride;
            float bw = std::pow(sigm(p[2]) * 2.f, 2.f) * anchors[q * 2];
            float bh = std::pow(sigm(p[3]) * 2.f, 2.f) * anchors[q * 2 + 1];
            out.push_back({cx - bw / 2, cy - bh / 2, bw, bh, conf, best});
        }
    }
}

int main(int argc, char** argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s <model dir> [threads] [threshold]\n", argv[0]); return 2; }
    std::string dir = argv[1];
    int threads = argc > 2 ? atoi(argv[2]) : 1;
    float thr = argc > 3 ? (float)atof(argv[3]) : 0.25f;
    std::map<std::string, std::string> files = {
        {"spaghetti", "spaghetti"}, {"warp", "yolov5n-warp"}, {"zwjc", "yolov5n-zwjc"}, {"ywjc", "yolov5n-ywjc"}};
    std::map<std::string, Model*> models;
    for (auto& kv : files) {
        Model* m = new Model;
        m->net.opt.num_threads = threads;
        m->net.opt.lightmode = true;
        std::string base = dir + "/" + kv.second;
        if (m->net.load_param((base + ".param").c_str()) || m->net.load_model((base + ".bin").c_str())) {
            fprintf(stderr, "cannot load %s\n", base.c_str()); delete m; continue;
        }
        if (kv.first == "spaghetti") { m->pnnx = true; m->fixed_w = 640; m->fixed_h = 384; }
        models[kv.first] = m;
    }
    fprintf(stderr, "k2ai-detect: %zu models, %d threads, threshold %.2f\n", models.size(), threads, thr);
    static const float A8[6] = {10, 13, 16, 30, 33, 23}, A16[6] = {30, 61, 62, 45, 59, 119},
                       A32[6] = {116, 90, 156, 198, 373, 326};
    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream ss(line);
        std::string name, path; ss >> name >> path;
        auto it = models.find(name);
        if (it == models.end()) {
            printf("{\"model\":\"%s\",\"error\":\"unknown model\"}\n", name.c_str()); fflush(stdout); continue;
        }
        int w, h, n;
        unsigned char* rgb = stbi_load(path.c_str(), &w, &h, &n, 3);
        if (!rgb) {
            printf("{\"model\":\"%s\",\"error\":\"cannot read image\"}\n", name.c_str()); fflush(stdout); continue;
        }
        auto t0 = std::chrono::steady_clock::now();
        Model* m = it->second;
        int tw, th;
        if (m->pnnx) { tw = m->fixed_w; th = m->fixed_h; }
        else {   // long side 640, both sides padded up to a multiple of 32
            float s = 640.f / std::max(w, h);
            tw = ((int)std::round(w * s) + 31) / 32 * 32; th = ((int)std::round(h * s) + 31) / 32 * 32;
        }
        float scale; int pl, pt;
        ncnn::Mat in = letterbox(rgb, w, h, tw, th, scale, pl, pt);
        stbi_image_free(rgb);
        ncnn::Extractor ex = m->net.create_extractor();
        std::vector<Obj> props;
        if (m->pnnx) {
            ex.input("in0", in);
            ncnn::Mat out; ex.extract("out0", out);
            for (int i = 0; i < out.h; i++) {
                const float* p = out.row(i);
                float conf = p[4] * p[5];
                if (conf >= thr) props.push_back({p[0] - p[2] / 2, p[1] - p[3] / 2, p[2], p[3], conf, 0});
            }
        } else {
            ex.input("images", in);
            ncnn::Mat o8, o16, o32;
            ex.extract("output", o8); ex.extract("353", o16); ex.extract("367", o32);
            raw_proposals(o8, 8, A8, tw, th, thr, props);
            raw_proposals(o16, 16, A16, tw, th, thr, props);
            raw_proposals(o32, 32, A32, tw, th, thr, props);
        }
        std::vector<Obj> det = nms(props, 0.45f);
        double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        printf("{\"model\":\"%s\",\"ms\":%.0f,\"w\":%d,\"h\":%d,\"det\":[", name.c_str(), ms, w, h);
        for (size_t i = 0; i < det.size(); i++) {
            const Obj& o = det[i];
            float x = (o.x - pl) / scale, y = (o.y - pt) / scale;
            printf("%s[%d,%.3f,%.0f,%.0f,%.0f,%.0f]", i ? "," : "", o.cls, o.prob, x, y, o.w / scale, o.h / scale);
        }
        printf("]}\n");
        fflush(stdout);
    }
    return 0;
}
