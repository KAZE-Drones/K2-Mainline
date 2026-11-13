// Creality K2 "transparent" UART: pass raw frames between the host and a
// closed-loop motor driver board hanging off an MCU UART.
//
// Port of CrealityOfficial/K2_Series_Klipper src/gd32/usart_transparent.c to
// mainline Klipper's src/stm32 (STM32F103 / GD32F303 register clone).
// Same host commands and behaviour as the stock firmware:
//   config_transparent oid=%c release=%c
//   transparent_send oid=%c write=%*s timeout_ms=%u
//   transparent_response oid=%c read=%*s
// A reply frame is F7 ADDR LEN ... and is LEN + 3 bytes long. The response is
// sent when that many bytes arrived, or empty when timeout_ms passes without
// a byte (the timeout restarts on every received byte).
//
// This file may be distributed under the terms of the GNU GPLv3 license.

#include <string.h> // memcpy
#include "autoconf.h" // CONFIG_STM32_TRANSPARENT_BAUD
#include "basecmd.h" // oid_alloc
#include "board/gpio.h" // gpio_out_setup
#include "board/irq.h" // irq_disable
#include "board/misc.h" // timer_read_time
#include "command.h" // DECL_COMMAND
#include "internal.h" // enable_pclock
#include "sched.h" // DECL_TASK

#define USARTx USART3
#define GPIO_Rx GPIO('B', 11)
#define GPIO_Tx GPIO('B', 10)
DECL_CONSTANT_STR("RESERVE_PINS_transparent", "PB11,PB10");

// Poll the UART every half byte time
#define POLL_TICKS (CONFIG_CLOCK_FREQ / CONFIG_STM32_TRANSPARENT_BAUD * 5)
#define DATA_LEN_MAX 60
#define TIMEOUT_MS_MAX 50000

enum { TF_TX = 1<<0, TF_RX = 1<<1, TF_REPORT = 1<<2, TF_TIMEOUT = 1<<3 };

struct transparent {
    struct timer timer;
    uint32_t last_time, timeout_ticks;
    uint8_t flags, release;
    uint8_t tx_pos, tx_len, rx_pos, rx_len;
    uint8_t tx[DATA_LEN_MAX], rx[DATA_LEN_MAX];
};

static struct task_wake transparent_wake;

static void
usart_setup(void)
{
    enable_pclock((uint32_t)USARTx);
    uint32_t pclk = get_pclock_frequency((uint32_t)USARTx);
    uint32_t div = DIV_ROUND_CLOSEST(pclk, CONFIG_STM32_TRANSPARENT_BAUD);
    USARTx->CR1 = 0;
    USARTx->CR2 = 0;
    USARTx->CR3 = 0;
    USARTx->BRR = (((div / 16) << USART_BRR_DIV_Mantissa_Pos)
                   | ((div % 16) << USART_BRR_DIV_Fraction_Pos));
    // 8N1, polled: no interrupts
    USARTx->CR1 = USART_CR1_UE | USART_CR1_RE | USART_CR1_TE;
    // On the stm32f1 an alternate-function INPUT must be a plain input:
    // pullup=1 selects that (pullup=0 would make the pin an AF output).
    gpio_peripheral(GPIO_Rx, GPIO_FUNCTION(7), 1);
    gpio_peripheral(GPIO_Tx, GPIO_FUNCTION(7), 0);
}

// Hand the pins back as plain GPIO (Tx low push-pull, Rx floating input)
static void
usart_release(void)
{
    USARTx->CR1 = 0;
    gpio_out_setup(GPIO_Tx, 0);
    gpio_in_setup(GPIO_Rx, 0);
}

static void
rx_done(struct transparent *t, uint8_t flag)
{
    t->flags = flag;
    sched_wake_task(&transparent_wake);
}

// Timer: move bytes in and out of the UART
static uint_fast8_t
transparent_event(struct timer *timer)
{
    struct transparent *t = container_of(timer, struct transparent, timer);
    uint32_t sr = USARTx->SR;

    if (t->flags & TF_RX) {
        if (sr & (USART_SR_RXNE | USART_SR_ORE)) {
            // Reading SR then DR also clears an overrun
            uint8_t data = USARTx->DR;
            t->rx[t->rx_pos] = data;
            if (t->rx_pos == 2) {
                uint32_t len = (uint32_t)data + 3;
                if (len > DATA_LEN_MAX) {
                    // Not a sane frame: report it as a timeout
                    t->rx_len = 0;
                    rx_done(t, TF_TIMEOUT);
                    return SF_DONE;
                }
                t->rx_len = len;
            }
            t->rx_pos++;
            t->last_time = timer_read_time();
            if (t->rx_len && t->rx_pos >= t->rx_len) {
                rx_done(t, TF_REPORT);
                return SF_DONE;
            }
        } else if (timer_read_time() - t->last_time > t->timeout_ticks) {
            t->rx_len = 0;
            rx_done(t, TF_TIMEOUT);
            return SF_DONE;
        }
    } else if (t->flags & TF_TX) {
        if (sr & USART_SR_TXE) {
            USARTx->DR = t->tx[t->tx_pos++];
            if (t->tx_pos >= t->tx_len) {
                t->flags = TF_RX;
                t->last_time = timer_read_time();
            }
        }
    }

    t->timer.waketime += POLL_TICKS;
    return SF_RESCHEDULE;
}

void
command_config_transparent(uint32_t *args)
{
    struct transparent *t = oid_alloc(args[0], command_config_transparent
                                      , sizeof(*t));
    t->timer.func = transparent_event;
    t->release = args[1];
    // With release set the UART is only on the pins during a transfer
    if (!t->release)
        usart_setup();
}
DECL_COMMAND(command_config_transparent,
             "config_transparent oid=%c release=%c");

void
command_transparent_send(uint32_t *args)
{
    struct transparent *t = oid_lookup(args[0], command_config_transparent);
    uint8_t len = args[1];
    uint8_t *write = command_decode_ptr(args[2]);
    uint32_t timeout_ms = args[3];

    // A transfer is still running: ignore, as the stock firmware does
    if (t->flags & (TF_TX | TF_RX))
        return;
    if (!len || len > DATA_LEN_MAX)
        shutdown("transparent data length invalid");
    if (timeout_ms > TIMEOUT_MS_MAX)
        timeout_ms = TIMEOUT_MS_MAX;

    memcpy(t->tx, write, len);
    t->tx_len = len;
    t->tx_pos = t->rx_pos = t->rx_len = 0;
    t->timeout_ticks = timer_from_us(timeout_ms * 1000);

    if (t->release)
        usart_setup();
    // Drop any stale received byte
    (void)USARTx->SR;
    (void)USARTx->DR;

    irq_disable();
    t->flags = TF_TX;
    t->timer.waketime = timer_read_time() + timer_from_us(200);
    sched_add_timer(&t->timer);
    irq_enable();
}
DECL_COMMAND(command_transparent_send,
             "transparent_send oid=%c write=%*s timeout_ms=%u");

// Report a finished transfer to the host
void
transparent_task(void)
{
    if (!sched_check_wake(&transparent_wake))
        return;
    uint8_t oid;
    struct transparent *t;
    foreach_oid(oid, t, command_config_transparent) {
        if (!(t->flags & (TF_REPORT | TF_TIMEOUT)))
            continue;
        irq_disable();
        sched_del_timer(&t->timer);
        uint8_t len = (t->flags & TF_REPORT) ? t->rx_len : 0;
        t->flags = 0;
        irq_enable();
        sendf("transparent_response oid=%c read=%*s", oid, len, t->rx);
        if (t->release)
            usart_release();
    }
}
DECL_TASK(transparent_task);

void
transparent_shutdown(void)
{
    uint8_t oid;
    struct transparent *t;
    foreach_oid(oid, t, command_config_transparent) {
        t->flags = 0;
    }
}
DECL_SHUTDOWN(transparent_shutdown);
