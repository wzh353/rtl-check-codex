#include <vpi_user.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct event_site {
    char *marker;
    vpiHandle event, counter;
    vpiHandle *sources, *sequence, *held;
    unsigned signals, slots, occurrence;
    uint64_t ordinal, last_tick;
};

static uint64_t current_tick(void)
{
    s_vpi_time now = {0};
    now.type = vpiSimTime;
    vpi_get_time(NULL, &now);
    return ((uint64_t)now.high << 32) | now.low;
}

static void write_ordinal(vpiHandle target, uint64_t ordinal)
{
    s_vpi_vecval words[2] = {{0, 0}, {0, 0}};
    s_vpi_value value = {0};
    words[0].aval = (PLI_INT32)(uint32_t)ordinal;
    words[1].aval = (PLI_INT32)(uint32_t)(ordinal >> 32);
    value.format = vpiVectorVal;
    value.value.vector = words;
    vpi_put_value(target, &value, NULL, vpiNoDelay);
}

/* Icarus invokes this callback at each named-event trigger, before the triggering
   process continues. An always @(event) thread can miss back-to-back triggers. */
static PLI_INT32 capture(p_cb_data callback)
{
    struct event_site *site = (struct event_site *)callback->user_data;
    s_vpi_value value = {0};
    uint64_t tick = current_tick();
    unsigned index, lane;
    site->occurrence = site->ordinal && tick == site->last_tick ? site->occurrence + 1 : 1;
    site->last_tick = tick;
    site->ordinal++;
    lane = site->occurrence - 1;
    write_ordinal(site->counter, site->ordinal);
    if (lane < site->slots) write_ordinal(site->sequence[lane], site->ordinal);
    vpi_printf("%s|%" PRIu64 "|%" PRIu64, site->marker, tick, site->ordinal);
    for (index = 0; index < site->signals; index++) {
        value.format = vpiBinStrVal;
        vpi_get_value(site->sources[index], &value);
        vpi_printf("|%s", value.value.str);
        if (lane < site->slots) {
            vpi_put_value(site->held[(size_t)lane * site->signals + index], &value, NULL, vpiNoDelay);
        }
    }
    vpi_printf("\n");
    return 0;
}

static PLI_INT32 start_site(p_cb_data callback)
{
    struct event_site *site = (struct event_site *)callback->user_data;
    s_cb_data watch = {0};
    unsigned lane;
    write_ordinal(site->counter, 0);
    for (lane = 0; lane < site->slots; lane++) write_ordinal(site->sequence[lane], 0);
    watch.reason = cbValueChange;
    watch.cb_rtn = capture;
    watch.obj = site->event;
    watch.user_data = callback->user_data;
    if (vpi_register_cb(&watch)) vpi_printf("%s|armed\n", site->marker);
    return 0;
}

static void free_site(struct event_site *site)
{
    if (site) {
        free(site->marker);
        free(site->sources);
        free(site->sequence);
        free(site->held);
        free(site);
    }
}

static PLI_INT32 finish_site(p_cb_data callback)
{
    struct event_site *site = (struct event_site *)callback->user_data;
    vpi_printf("RTL_EVENT_END|%s|%" PRIu64 "|%" PRIu64 "\n", site->marker, current_tick(), site->ordinal);
    free_site(site);
    return 0;
}

static unsigned count_arg(vpiHandle arguments)
{
    vpiHandle arg = vpi_scan(arguments);
    s_vpi_value value = {0};
    if (!arg || vpi_get(vpiType, arg) != vpiConstant) return 0;
    value.format = vpiIntVal;
    vpi_get_value(arg, &value);
    return value.value.integer > 0 ? (unsigned)value.value.integer : 0;
}

/* Only registers declared inside the generated probe may be written. */
static vpiHandle probe_register(vpiHandle arguments, vpiHandle scope)
{
    vpiHandle reg = vpi_scan(arguments);
    if (!reg || vpi_get(vpiType, reg) != vpiReg ||
        !vpi_compare_objects(vpi_handle(vpiScope, reg), scope)) return NULL;
    return reg;
}

static PLI_INT32 register_site(PLI_BYTE8 *unused)
{
    vpiHandle call = vpi_handle(vpiSysTfCall, NULL);
    vpiHandle scope = vpi_handle(vpiScope, call);
    vpiHandle arguments = vpi_iterate(vpiArgument, call);
    struct event_site *site = calloc(1, sizeof *site);
    s_vpi_value marker = {0};
    s_cb_data startup = {0}, end = {0};
    vpiHandle tag;
    unsigned index, lane;
    (void)unused;
    if (!site || !arguments || strncmp(vpi_get_str(vpiFullName, scope), "rtlcheck_accept_", 16) != 0) goto invalid;
    tag = vpi_scan(arguments);
    if (!tag || vpi_get(vpiType, tag) != vpiConstant) goto invalid;
    marker.format = vpiStringVal;
    vpi_get_value(tag, &marker);
    site->marker = malloc(strlen(marker.value.str) + 1);
    if (!site->marker) goto invalid;
    strcpy(site->marker, marker.value.str);
    site->event = vpi_scan(arguments);
    if (!site->event || vpi_get(vpiType, site->event) != vpiNamedEvent) goto invalid;
    site->counter = probe_register(arguments, scope);
    if (!site->counter || vpi_get(vpiSize, site->counter) != 64) goto invalid;
    site->signals = count_arg(arguments);
    if (!site->signals) goto invalid;
    site->slots = count_arg(arguments);
    if (!site->slots || site->slots > SIZE_MAX / sizeof(vpiHandle) / site->signals) goto invalid;
    site->sources = calloc(site->signals, sizeof(vpiHandle));
    site->sequence = calloc(site->slots, sizeof(vpiHandle));
    site->held = calloc((size_t)site->slots * site->signals, sizeof(vpiHandle));
    if (!site->sources || !site->sequence || !site->held) goto invalid;
    for (index = 0; index < site->signals; index++) {
        site->sources[index] = vpi_scan(arguments);
        if (!site->sources[index]) goto invalid;
    }
    for (lane = 0; lane < site->slots; lane++) {
        site->sequence[lane] = probe_register(arguments, scope);
        if (!site->sequence[lane] || vpi_get(vpiSize, site->sequence[lane]) != 64) goto invalid;
        for (index = 0; index < site->signals; index++) {
            vpiHandle held = probe_register(arguments, scope);
            if (!held || vpi_get(vpiSize, held) != vpi_get(vpiSize, site->sources[index])) goto invalid;
            site->held[(size_t)lane * site->signals + index] = held;
        }
    }
    vpi_free_object(arguments);
    startup.reason = cbStartOfSimulation;
    startup.cb_rtn = start_site;
    startup.user_data = (PLI_BYTE8 *)site;
    end.reason = cbEndOfSimulation;
    end.cb_rtn = finish_site;
    end.user_data = startup.user_data;
    vpi_register_cb(&startup);
    vpi_register_cb(&end);
    return 0;
invalid:
    vpi_printf("RTL assertion event probe could not register the generated site.\n");
    free_site(site);
    return 0;
}

struct process_wait;
struct edge_watch {
    struct process_wait *owner;
    vpiHandle pin, count_reg;
    unsigned index, polarity;
    int previous;
    uint64_t count;
};
struct process_wait {
    char *marker;
    vpiHandle arm_event, capture_event, history_reg;
    uint64_t sequence, history;
    int armed;
    struct edge_watch inputs[2];
};

static int read_scalar(vpiHandle pin)
{
    s_vpi_value value = {0};
    value.format = vpiScalarVal;
    vpi_get_value(pin, &value);
    return value.value.scalar;
}

static char scalar_bit(int value)
{
    switch (value) {
        case vpi0: return '0';
        case vpi1: return '1';
        case vpiX: return 'X';
        case vpiZ: return 'Z';
        default: return '?';
    }
}

static unsigned scalar_code(int value)
{
    return value == vpi0 ? 0u : value == vpi1 ? 1u : value == vpiX ? 2u : 3u;
}

static PLI_INT32 arm_wait(p_cb_data cb)
{
    struct process_wait *wait = (struct process_wait *)cb->user_data;
    unsigned i;
    wait->armed = 1;
    wait->sequence++;
    wait->history = 0;
    write_ordinal(wait->history_reg, 0);
    for (i = 0; i < 2; i++) {
        wait->inputs[i].count = 0;
        write_ordinal(wait->inputs[i].count_reg, 0);
    }
    vpi_printf("%s|arm|%" PRIu64 "|%" PRIu64 "\n", wait->marker, wait->sequence, current_tick());
    return 0;
}

static PLI_INT32 leave_wait(p_cb_data cb)
{
    struct process_wait *wait = (struct process_wait *)cb->user_data;
    wait->armed = 0;
    return 0;
}

static PLI_INT32 observe_pin(p_cb_data cb)
{
    struct edge_watch *watch = (struct edge_watch *)cb->user_data;
    const int before = watch->previous;
    const int after = read_scalar(watch->pin);
    const int active = watch->polarity == 1 ? vpi1 : vpi0;
    const int inactive = watch->polarity == 1 ? vpi0 : vpi1;
    watch->previous = after;
    if (before == after || !watch->owner->armed) return 0;
    /* 0 -> X/Z and X/Z -> 1 are positive edges. X <-> Z is neither edge. */
    if (before != inactive && after != active) return 0;
    watch->count++;
    write_ordinal(watch->count_reg, watch->count);
    /* One byte per eligible transition, oldest first, with the last eight
       retained in a GTKWave lane even when the physical pin settles this tick. */
    watch->owner->history = (watch->owner->history << 8) | (watch->index << 4) |
                            (scalar_code(before) << 2) | scalar_code(after);
    write_ordinal(watch->owner->history_reg, watch->owner->history);
    vpi_printf("%s|edge|%" PRIu64 "|%" PRIu64 "|%u|%c|%c\n", watch->owner->marker,
               watch->owner->sequence, current_tick(), watch->index, scalar_bit(before), scalar_bit(after));
    return 0;
}

static int watch_changes(vpiHandle obj, PLI_INT32 (*fn)(p_cb_data), void *state)
{
    s_cb_data cb = {0};
    cb.reason = cbValueChange;
    cb.cb_rtn = fn;
    cb.obj = obj;
    cb.user_data = (PLI_BYTE8 *)state;
    return vpi_register_cb(&cb) != NULL;
}

static PLI_INT32 start_wait(p_cb_data cb)
{
    struct process_wait *wait = (struct process_wait *)cb->user_data;
    unsigned i;
    int ok = watch_changes(wait->arm_event, arm_wait, wait);
    ok &= watch_changes(wait->capture_event, leave_wait, wait);
    for (i = 0; i < 2; i++) {
        struct edge_watch *watch = &wait->inputs[i];
        watch->previous = read_scalar(watch->pin);
        ok &= watch_changes(watch->pin, observe_pin, watch);
    }
    if (ok) vpi_printf("%s|registered\n", wait->marker);
    return 0;
}

static PLI_INT32 finish_wait(p_cb_data cb)
{
    struct process_wait *wait = (struct process_wait *)cb->user_data;
    free(wait->marker);
    free(wait);
    return 0;
}

/* The original VVP thread synchronously emits the private arm event immediately
   before its wait, and the capture event immediately after it resumes. */
static PLI_INT32 register_wait(PLI_BYTE8 *unused)
{
    vpiHandle call = vpi_handle(vpiSysTfCall, NULL), scope = vpi_handle(vpiScope, call);
    vpiHandle args = vpi_iterate(vpiArgument, call), tag;
    s_vpi_value marker = {0};
    s_cb_data start = {0}, end = {0};
    struct process_wait *wait = calloc(1, sizeof *wait);
    unsigned i;
    (void)unused;
    if (!wait || !args || strncmp(vpi_get_str(vpiFullName, scope), "rtlcheck_accept_", 16) != 0) goto invalid;
    tag = vpi_scan(args);
    if (!tag || vpi_get(vpiType, tag) != vpiConstant) goto invalid;
    marker.format = vpiStringVal;
    vpi_get_value(tag, &marker);
    wait->marker = malloc(strlen(marker.value.str) + 1);
    if (!wait->marker) goto invalid;
    strcpy(wait->marker, marker.value.str);
    wait->arm_event = vpi_scan(args);
    wait->capture_event = vpi_scan(args);
    if (!wait->arm_event || !wait->capture_event || vpi_get(vpiType, wait->arm_event) != vpiNamedEvent ||
        vpi_get(vpiType, wait->capture_event) != vpiNamedEvent ||
        !vpi_compare_objects(vpi_handle(vpiScope, wait->arm_event), scope) ||
        !vpi_compare_objects(vpi_handle(vpiScope, wait->capture_event), scope)) goto invalid;
    for (i = 0; i < 2; i++) {
        struct edge_watch *watch = &wait->inputs[i];
        watch->owner = wait;
        watch->index = i;
        watch->pin = vpi_scan(args);
        watch->polarity = count_arg(args);
        watch->count_reg = probe_register(args, scope);
        if (!watch->pin || vpi_get(vpiSize, watch->pin) != 1 || watch->polarity < 1 || watch->polarity > 2 ||
            !watch->count_reg || vpi_get(vpiSize, watch->count_reg) != 64) goto invalid;
    }
    wait->history_reg = probe_register(args, scope);
    if (!wait->history_reg || vpi_get(vpiSize, wait->history_reg) != 64) goto invalid;
    vpi_free_object(args);
    start.reason = cbStartOfSimulation; start.cb_rtn = start_wait; start.user_data = (PLI_BYTE8 *)wait;
    end.reason = cbEndOfSimulation; end.cb_rtn = finish_wait; end.user_data = start.user_data;
    vpi_register_cb(&start);
    vpi_register_cb(&end);
    return 0;
invalid:
    if (wait) free(wait->marker);
    free(wait);
    vpi_printf("RTL process edge monitor could not register its private events and two scalar inputs.\n");
    return 0;
}

static void register_task(void)
{
    s_vpi_systf_data task = {0};
    task.type = vpiSysTask;
    task.tfname = "$rtlcheck_trace_site";
    task.compiletf = register_site;
    vpi_register_systf(&task);
    task.tfname = "$rtlcheck_trace_wait";
    task.compiletf = register_wait;
    vpi_register_systf(&task);
}

void (*vlog_startup_routines[])(void) = {register_task, NULL};
