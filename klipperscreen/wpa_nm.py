# K2 Plus: wpa_supplicant back end for KlipperScreen's network panel.
#
# KlipperScreen's panels/network.py talks to NetworkManager through ks_includes/sdbus_nm.SdbusNm.
# This OS runs Wi-Fi with wpa_supplicant + systemd-networkd (no NetworkManager), so this module offers
# the same methods, implemented on wpa_supplicant's control socket (plain AF_UNIX datagrams, no
# wpa_cli needed). panels/network.py imports it when sdbus_block is missing (ks_network_wpa.sh).
#
# Needs: the KlipperScreen service binds /run/wpa_supplicant into its chroot, and the wpa_supplicant
# config has update_config=1 so networks added on the screen survive a reboot.
import fcntl
import logging
import os
import socket
import struct
import time

CTRL_DIR = "/run/wpa_supplicant"


class enums:  # the two NetworkManager values the panel compares against
    class DeviceType:
        ETHERNET = 1
        WIFI = 2


def _quality(dbm):
    # NetworkManager's mapping of dBm to a 0..100 % quality
    try:
        v = int(dbm)
    except ValueError:
        return 0
    if v >= 0:
        return min(v, 100)
    v = max(-100, min(-40, v))
    return int((v + 100) * 100 / 60)


def _channel(freq):
    try:
        f = int(freq)
    except ValueError:
        return "?", "?"
    if f == 2484:
        return "2.4", "14"
    if 2412 <= f <= 2472:
        return "2.4", str((f - 2407) // 5)
    if 5035 <= f <= 5885:
        return "5", str((f - 5000) // 5)
    if 5955 <= f <= 7115:
        return "6", str((f - 5950) // 5)
    return "?", "?"


def _security(flags):
    if "EAP" in flags:
        return "802.1x"
    if "SAE" in flags and "PSK" not in flags:
        return "WPA-SAE"
    if "PSK" in flags:
        return "WPA-PSK"
    if "OWE" in flags:
        return "OWE"
    if "WEP" in flags:
        return "WEP"
    return "Open"


def _unescape(ssid):
    # wpa_supplicant prints non-printable SSID bytes as \xNN and escapes \ and "
    out = bytearray()
    i = 0
    while i < len(ssid):
        c = ssid[i]
        if c == "\\" and i + 1 < len(ssid):
            n = ssid[i + 1]
            if n == "x" and i + 3 < len(ssid):
                try:
                    out.append(int(ssid[i + 2:i + 4], 16))
                    i += 4
                    continue
                except ValueError:
                    pass
            out += n.encode()
            i += 2
            continue
        out += c.encode()
        i += 1
    return out.decode("utf-8", errors="ignore")


class WpaCtrl:
    def __init__(self, iface):
        self.path = os.path.join(CTRL_DIR, iface)
        self.local = f"/tmp/ks_wpa_{os.getpid()}_{iface}"
        self.sock = None

    def _open(self):
        if self.sock is not None:
            return
        try:
            os.unlink(self.local)
        except FileNotFoundError:
            pass
        s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        s.bind(self.local)
        s.connect(self.path)
        s.settimeout(3.0)
        self.sock = s

    def close(self):
        if self.sock is not None:
            self.sock.close()
            self.sock = None
        try:
            os.unlink(self.local)
        except FileNotFoundError:
            pass

    def cmd(self, command):
        for attempt in (1, 2):
            try:
                self._open()
                self.sock.send(command.encode())
                while True:
                    reply = self.sock.recv(65536).decode("utf-8", errors="replace")
                    if not reply.startswith("<"):  # skip unsolicited event messages
                        return reply.strip()
            except OSError as e:
                logging.warning(f"wpa_supplicant ctrl {command.split()[0]}: {e}")
                self.close()
                if attempt == 2:
                    return "FAIL"
        return "FAIL"


class WpaNm:
    def __init__(self, popup_callback):
        self.popup = popup_callback
        self.monitor_connection = False
        self.wifi_state = None
        self._scan_cache = (0.0, [])
        self._restore_enabled = None
        wl = [d["interface"] for d in self.get_all_network_devices()
              if d["type"] == enums.DeviceType.WIFI]
        self.wlan_iface = wl[0] if wl else None
        self.ctrl = WpaCtrl(self.wlan_iface) if self.wlan_iface else None
        self.wifi = self.ctrl is not None
        if self.ctrl and not os.path.exists(self.ctrl.path):
            raise RuntimeError(f"no wpa_supplicant control socket at {self.ctrl.path}")
        self._enabled = self._status().get("wpa_state") not in ("DISCONNECTED",
                                                                "INTERFACE_DISABLED")

    # ---- interfaces ----
    @staticmethod
    def _iface_type(iface):
        base = f"/sys/class/net/{iface}"
        try:
            with open(f"{base}/type") as f:
                if f.read().strip() != "1":  # ARPHRD_ETHER only (skips lo, sit0)
                    return None
        except OSError:
            return None
        if os.path.isdir(f"{base}/wireless") or os.path.isdir(f"{base}/phy80211"):
            return enums.DeviceType.WIFI
        if os.path.exists(f"{base}/device"):
            return enums.DeviceType.ETHERNET
        return None

    def get_interfaces(self):
        return sorted(os.listdir("/sys/class/net"))

    def get_all_network_devices(self):
        devs = []
        for iface in self.get_interfaces():
            t = self._iface_type(iface)
            if t is not None:
                devs.append({"path": iface, "interface": iface, "type": t})
        return devs

    def get_wireless_interfaces(self):
        return [self.wlan_iface] if self.wlan_iface else []

    def get_ip_for_interface(self, iface):
        if not iface:
            return "?"
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            packed = fcntl.ioctl(s.fileno(), 0x8915,  # SIOCGIFADDR
                                 struct.pack("256s", iface[:15].encode()))
            return socket.inet_ntoa(packed[20:24])
        except OSError:
            return "?"
        finally:
            s.close()

    def get_primary_interface(self):
        best = None
        try:
            with open("/proc/net/route") as f:
                for line in f.readlines()[1:]:
                    p = line.split()
                    if len(p) > 6 and p[1] == "00000000" and int(p[3], 16) & 2:
                        metric = int(p[6])
                        if best is None or metric < best[0]:
                            best = (metric, p[0])
        except OSError:
            pass
        if best:
            return best[1]
        if self.wlan_iface:
            return self.wlan_iface
        devs = self.get_all_network_devices()
        return devs[0]["interface"] if devs else None

    def set_selected_interface(self, iface):
        self._selected_interface = iface
        return True

    def get_selected_interface(self):
        return getattr(self, "_selected_interface", None)

    # ---- wpa_supplicant state ----
    def _status(self):
        if not self.ctrl:
            return {}
        st = {}
        for line in self.ctrl.cmd("STATUS").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                st[k] = v
        return st

    def get_interface_status(self):
        return self._status().get("wpa_state", "UNKNOWN")

    def _list_networks(self):
        nets = []
        if not self.ctrl:
            return nets
        for line in self.ctrl.cmd("LIST_NETWORKS").splitlines()[1:]:
            p = line.split("\t")
            if len(p) >= 2:
                nets.append({"id": p[0], "ssid": _unescape(p[1]),
                             "flags": p[3] if len(p) > 3 else ""})
        return nets

    def get_known_networks(self):
        return [{"SSID": n["ssid"], "UUID": n["id"]} for n in self._list_networks()]

    def is_known(self, ssid):
        return any(n["ssid"] == ssid for n in self._list_networks())

    def _net_id(self, ssid):
        return next((n["id"] for n in self._list_networks() if n["ssid"] == ssid), None)

    def is_wifi_enabled(self):
        return self._enabled

    def get_networks(self):
        if not self.ctrl:
            return []
        t, cached = self._scan_cache
        if time.monotonic() - t < 2.0:
            return cached
        known = {n["ssid"] for n in self._list_networks()}
        best = {}
        for line in self.ctrl.cmd("SCAN_RESULTS").splitlines()[1:]:
            p = line.split("\t")
            if len(p) < 5 or not p[4]:
                continue  # hidden network
            ssid = _unescape(p[4])
            band, chan = _channel(p[1])
            net = {
                "SSID": ssid,
                "known": ssid in known,
                "security": _security(p[3]),
                "frequency": band,
                "channel": chan,
                "signal_level": _quality(p[2]),
                "BSSID": p[0],
            }
            # one row per SSID (the strongest access point), like a phone's Wi-Fi list
            if ssid not in best or net["signal_level"] > best[ssid]["signal_level"]:
                best[ssid] = net
        nets = sorted(best.values(), key=lambda n: n["signal_level"], reverse=True)
        self._scan_cache = (time.monotonic(), nets)
        return nets

    def get_bssid_from_ssid(self, ssid):
        return next((n["BSSID"] for n in self.get_networks() if n["SSID"] == ssid), None)

    def get_connected_bssid(self):
        st = self._status()
        if st.get("wpa_state") != "COMPLETED":
            return None
        ssid = st.get("ssid")
        # the list shows the strongest AP per SSID; report that row as the connected one
        row = next((n["BSSID"] for n in self.get_networks()
                    if ssid is not None and n["SSID"] == _unescape(ssid)), None)
        return row or st.get("bssid")

    def get_security_type(self, ssid):
        return next((n["security"] for n in self.get_networks() if n["SSID"] == ssid), None)

    # ---- changes ----
    def _ok(self, reply):
        return reply.strip() == "OK"

    def _save(self):
        if not self._ok(self.ctrl.cmd("SAVE_CONFIG")):
            logging.warning("wpa_supplicant SAVE_CONFIG failed (update_config=1 missing?)")
            self.popup(_("Network saved until the next restart only"), 2)

    def add_network(self, ssid, psk, eap_method=None, identity="", phase2=None):
        sec = self.get_security_type(ssid)
        if sec is None:
            return {"error": "network_not_found", "message": _("Network not found")}
        if sec in ("WPA-PSK", "WPA-SAE") and not (8 <= len(psk) <= 63):
            return {"error": "psk_invalid", "message": _("Invalid password")}
        old = self._net_id(ssid)
        nid = self.ctrl.cmd("ADD_NETWORK")
        if not nid.isdigit():
            return {"error": "unknown", "message": _("Couldn't add network")}

        def q(v):
            # wpa_supplicant takes a quoted value literally up to the LAST quote: no escaping
            return '"' + v + '"'

        sets = [("ssid", ssid.encode().hex()), ("scan_ssid", "1")]
        if sec == "Open":
            sets.append(("key_mgmt", "NONE"))
        elif sec == "OWE":
            sets += [("key_mgmt", "OWE"), ("ieee80211w", "2")]
        elif sec == "WPA-PSK":
            sets += [("key_mgmt", "WPA-PSK"), ("psk", q(psk))]
        elif sec == "WPA-SAE":
            sets += [("key_mgmt", "SAE"), ("psk", q(psk)), ("ieee80211w", "2")]
        elif sec == "802.1x":
            sets += [("key_mgmt", "WPA-EAP"), ("eap", (eap_method or "peap").upper()),
                     ("identity", q(identity)), ("password", q(psk))]
            if phase2:
                key = "autheap" if eap_method == "ttls" else "auth"
                sets.append(("phase2", q(f"{key}={phase2.upper()}")))
        elif sec == "WEP":
            sets += [("key_mgmt", "NONE"), ("wep_key0", q(psk)), ("auth_alg", "SHARED")]
        else:
            self.ctrl.cmd(f"REMOVE_NETWORK {nid}")
            return {"error": "unknown_security_type", "message": _("Unknown security type")}
        for key, val in sets:
            if not self._ok(self.ctrl.cmd(f"SET_NETWORK {nid} {key} {val}")):
                self.ctrl.cmd(f"REMOVE_NETWORK {nid}")
                if key in ("psk", "password", "wep_key0"):
                    return {"error": "psk_invalid", "message": _("Invalid password")}
                return {"error": "unknown", "message": _("Couldn't add network") + f"\n{key}"}
        if old is not None:  # replace the saved entry for this SSID
            self.ctrl.cmd(f"REMOVE_NETWORK {old}")
        self.ctrl.cmd(f"DISABLE_NETWORK {nid}")  # connect() enables it
        self._save()
        self._scan_cache = (0.0, [])
        return {"status": "success"}

    def connect(self, ssid):
        nid = self._net_id(ssid)
        if nid is None:
            self.popup(f"SSID '{ssid}' not found among saved connections")
            return None
        self.popup(f"{ssid}\n{_('Starting WiFi Association')}", 1)
        # SELECT_NETWORK disables every other network; remember which were enabled so they come
        # back (and are saved enabled) once this one is connected
        self._restore_enabled = [n["id"] for n in self._list_networks()
                                 if n["id"] != nid and "[DISABLED]" not in n["flags"]]
        self.ctrl.cmd(f"ENABLE_NETWORK {nid}")
        self.ctrl.cmd(f"SELECT_NETWORK {nid}")
        self.ctrl.cmd("RECONNECT")
        self._enabled = True
        # The panel stops its own monitor right after connect(), so watch here: on success put
        # the other networks back; after 45 s without success fall back to them (a wrong password
        # must not leave the printer off WiFi until the next restart).
        self._connect_started = time.monotonic()
        self._connect_ssid = ssid
        from gi.repository import GLib
        GLib.timeout_add_seconds(3, self._watch_connect)
        return nid

    def _watch_connect(self):
        if self._restore_enabled is None:
            return False
        st = self._status()
        if st.get("wpa_state") == "COMPLETED" and _unescape(st.get("ssid", "")) == self._connect_ssid:
            self._restore_others()
            return False
        if time.monotonic() - self._connect_started > 45:
            logging.info(f"WiFi: {self._connect_ssid} did not connect in 45 s, falling back")
            self._restore_others()
            self.popup(_("Connection failed") + f": {self._connect_ssid}\n"
                       + _("Back to the saved networks"), 3)
            return False
        return True

    def _restore_others(self):
        if self._restore_enabled:
            for nid in self._restore_enabled:
                self.ctrl.cmd(f"ENABLE_NETWORK {nid}")
            self._save()
        self._restore_enabled = None

    def disconnect_network(self):
        self.ctrl.cmd("DISCONNECT")

    def delete_network(self, ssid):
        nid = self._net_id(ssid)
        if nid is None:
            logging.debug(f"SSID '{ssid}' not found among saved connections")
            return
        self.ctrl.cmd(f"REMOVE_NETWORK {nid}")
        self._save()
        self._scan_cache = (0.0, [])

    def rescan(self):
        if self.ctrl:
            self.ctrl.cmd("SCAN")
            self._scan_cache = (0.0, [])

    def toggle_wifi(self, enable):
        if enable:
            self.ctrl.cmd("RECONNECT")
        else:
            self.ctrl.cmd("DISCONNECT")
            self.popup(_("WiFi off: Mainsail and SSH over WiFi stop until it is switched back on"
                         " (or the printer restarts)"), 2)
        self._enabled = enable

    def monitor_connection_status(self):
        if not self.ctrl:
            self.set_connection_monitoring(False)
            return False
        state = self.get_interface_status()
        if state == "COMPLETED" and self.get_ip_for_interface(self.wlan_iface) == "?":
            state = "COMPLETED_NO_IP"
        if state != self.wifi_state:
            logging.debug(f"wpa_state {self.wifi_state} -> {state}")
            if self.wifi_state is None:
                pass
            elif state in ("AUTHENTICATING", "ASSOCIATING", "ASSOCIATED", "4WAY_HANDSHAKE",
                           "GROUP_HANDSHAKE"):
                self.popup(_("Connecting"), 1)
            elif state == "COMPLETED_NO_IP":
                self.popup(_("Getting IP address"), 1)
            elif state == "COMPLETED":
                self.popup(_("Network connected"), 1)
            elif state in ("DISCONNECTED", "INACTIVE"):
                self.popup(_("Network disconnected"), 2)
            self.wifi_state = state
        return self.monitor_connection

    def set_connection_monitoring(self, enable):
        self.monitor_connection = enable
