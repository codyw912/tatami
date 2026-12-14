//! Covers for the slivers of parked windows.
//!
//! macOS refuses to move a window fully off screen (see park_rect in the engine).
//! Some apps keep drawing as long as one point of the window is visible.
//!
//! The covers come from where the parked windows are, not from where they were asked to
//! be: a window on its way somewhere else is covered only while its sliver is there.
const std = @import("std");
const geometry = @import("geometry.zig");
const engine_module = @import("engine.zig");

const Rect = geometry.Rect;
const Engine = engine_module.Engine;
const Monitor = engine_module.Monitor;

/// Four for each monitor, in the order of the parking spots: the right and the left edge
/// at the bottom, then the right and the left edge at the top.
pub const covers_max = engine_module.monitors_max * 4;

/// One rect per slot, Rect.zero for a slot that needs no cover. Slivers that share an edge
/// and a corner get one cover, from the highest of them to the lowest. Each cover is one
/// point wide and stays on its own display, whatever of the window shows on the others.
pub fn covers(engine: *const Engine) [covers_max]Rect {
    var result: [covers_max]Rect = @splat(Rect.zero);
    if (!engine.config.occlude_parked or engine.stopped or engine.adopting or
        engine.monitors_count == 0) return result;
    for (&engine.windows) |*window| {
        if (window.id == 0 or !window.managed() or window.sticky) continue;
        if (!window.desired_valid or window.float_return_until_ms != 0) continue;
        const monitor_index = engine.workspace_monitor(window.workspace);
        const monitor = &engine.monitors[monitor_index];
        if (monitor.workspace == window.workspace) continue;
        const spot = spot_find(monitor, window.actual) orelse continue;
        const frame = monitor.frame;
        const top = @max(window.actual.y, frame.y);
        const bottom = @min(window.actual.bottom(), frame.bottom());
        const cover = &result[@as(u32, monitor_index) * 4 + spot];
        if (cover.h == 0) {
            const x = if (spot % 2 == 0) frame.right() - 1 else frame.x;
            cover.* = Rect.init(x, top, 1, bottom - top);
        } else {
            const merged_top = @min(cover.y, top);
            cover.h = @max(cover.bottom(), bottom) - merged_top;
            cover.y = merged_top;
        }
    }
    return result;
}

/// The parking spot whose sliver the frame shows on the monitor: exactly one point across
/// at its left or right edge, at the bottom (or as far above it as macOS lifts a window)
/// or at the top of the visible area. Null for anything else.
fn spot_find(monitor: *const Monitor, actual: Rect) ?u32 {
    const frame = monitor.frame;
    if (actual.overlap(frame, .x) != 1 or actual.overlap(frame, .y) <= 0) return null;
    const side: u32 = if (actual.x == frame.right() - 1)
        0
    else if (actual.right() - 1 == frame.x)
        1
    else
        return null;
    const lowest = frame.bottom() - 1;
    const row: u32 = if (actual.y == monitor.visible.y)
        1
    else if (actual.y <= lowest and actual.y >= lowest - engine_module.park_lift_max)
        0
    else
        return null;
    return row * 2 + side;
}

const config_module = @import("config.zig");
const sim = @import("sim.zig");

const MonitorInfo = engine_module.MonitorInfo;

var tested: Engine = undefined;
var simulator: sim.Simulator = undefined;

fn boot() *sim.Simulator {
    var config: config_module.Config = undefined;
    config.load_default();
    config.occlude_parked = true;
    tested.init(&config);
    simulator.init(&tested, .{ .seed = 1, .faults = false });
    return &simulator;
}

/// Opens a window and lets the OS report it, so that windows appear in the order written.
fn open(os: *sim.Simulator, app: i32, options: sim.Simulator.WindowOptions) engine_module.WindowId {
    const id = os.window_open(app, options);
    os.advance(1);
    return id;
}

/// A display with a 38 point menu bar and the Dock hidden, as in the simulator.
fn display(id: u32, x: i32, y: i32, w: i32, h: i32, main: bool) MonitorInfo {
    return .{
        .display = id,
        .frame = Rect.init(x, y, w, h),
        .visible = Rect.init(x, y + 38, w, h - 38),
        .main = main,
    };
}

const Cover = struct { slot: u32, rect: Rect };

/// Every slot is as listed, and the ones not listed are empty.
fn expect_covers(expected: []const Cover) !void {
    var want: [covers_max]Rect = @splat(Rect.zero);
    for (expected) |cover| want[cover.slot] = cover.rect;
    const found = covers(&tested);
    for (want, found, 0..) |a, b, slot| {
        if (a.eql(b)) continue;
        std.debug.print("slot {d}: expected {any}, found {any}\n", .{ slot, a, b });
        return error.TestUnexpectedResult;
    }
}

test "parked windows that macOS lifts share one cover down to the bottom" {
    const os = boot();
    const app = os.app_launch("Zed", "dev.zed.Zed");
    _ = open(os, app, .{ .title_bar = 32 });
    _ = open(os, app, .{ .title_bar = 40 });
    os.settle();
    try expect_covers(&.{});
    os.command_run("workspace 2");
    os.settle();
    // Lifted 31 and 39 points above the bottom row of the laptop screen.
    try expect_covers(&.{.{ .slot = 0, .rect = Rect.init(1727, 1077, 1, 40) }});
    tested.config.occlude_parked = false;
    try expect_covers(&.{});
    tested.config.occlude_parked = true;
    os.command_run("workspace 1");
    os.settle();
    try expect_covers(&.{});
}

// Laptop in the middle, a display to the left of it, and one above that straddles both.
const above_and_left = [_]MonitorInfo{
    display(1, 0, 0, 1728, 1117, true),
    display(2, -2560, 0, 2560, 1440, false),
    display(3, -1200, -900, 1200, 900, false),
};

test "displays left of and above the main one are covered at their own edges" {
    const os = boot();
    os.displays_set(&above_and_left);
    const app = os.app_launch("Zed", "dev.zed.Zed");
    // Monitors in order: left, above, laptop. Both bottom corners of the display above
    // lie over the others, so its window waits at the top of it.
    os.command_run("focus-monitor 2");
    _ = open(os, app, .{});
    os.settle();
    os.command_run("workspace 9");
    os.settle();
    os.command_run("focus-monitor 1");
    _ = open(os, app, .{});
    os.settle();
    os.command_run("workspace 8");
    os.settle();
    try expect_covers(&.{
        .{ .slot = 0, .rect = Rect.init(-1, 1439, 1, 1) },
        .{ .slot = 6, .rect = Rect.init(-1, -862, 1, 862) },
    });
}

const three_across = [_]MonitorInfo{
    display(2, -2560, 0, 2560, 1440, false),
    display(1, 0, 0, 1728, 1117, true),
    display(3, 1728, 0, 2560, 1440, false),
};

test "a sliver is covered on its own display, not where the window reaches the next" {
    const os = boot();
    os.displays_set(&three_across);
    const app = os.app_launch("Zed", "dev.zed.Zed");
    os.command_run("focus-monitor 2");
    _ = open(os, app, .{});
    os.settle();
    os.command_run("workspace 9");
    os.settle();
    // Every spot shows some of the window on a neighbour; the bottom right shows least.
    // The rest of the window lies on the display to the right, uncovered.
    try expect_covers(&.{.{ .slot = 4, .rect = Rect.init(1727, 1116, 1, 1) }});
}

test "windows that are not parked, and an engine that is not running, get no covers" {
    const os = boot();
    const app = os.app_launch("Zed", "dev.zed.Zed");
    const a = open(os, app, .{ .title_bar = 40 });
    _ = open(os, app, .{});
    os.settle();
    os.command_run("workspace 2");
    os.settle();
    try expect_covers(&.{.{ .slot = 0, .rect = Rect.init(1727, 1077, 1, 40) }});
    // A minimized window stays where it was, but out of the engine's hands.
    os.window_minimize(a, true);
    os.settle();
    try expect_covers(&.{.{ .slot = 0, .rect = Rect.init(1727, 1116, 1, 1) }});
    os.displays_sleep();
    try expect_covers(&.{});
    os.monitors_set(0);
    os.settle();
    try expect_covers(&.{.{ .slot = 0, .rect = Rect.init(1727, 1116, 1, 1) }});
    os.adoption(.begin);
    try expect_covers(&.{});
    os.adoption(.end);
    os.command_run("quit");
    try expect_covers(&.{});
}

test "an unplugged display loses its covers and a window on its way is covered where it is" {
    const os = boot();
    os.monitors_set(1); // Laptop on the left, external display on the right.
    const app = os.app_launch("Zed", "dev.zed.Zed");
    _ = open(os, app, .{});
    os.settle();
    os.command_run("focus-monitor 2");
    _ = open(os, app, .{});
    os.settle();
    os.command_run("workspace 9");
    os.settle();
    os.command_run("focus-monitor 1");
    os.settle();
    os.command_run("workspace 8");
    os.settle();
    // The laptop's right corner lies against the external display: its window waits left.
    const connected = [_]Cover{
        .{ .slot = 1, .rect = Rect.init(0, 1116, 1, 1) },
        .{ .slot = 4, .rect = Rect.init(4287, 1439, 1, 1) },
    };
    try expect_covers(&connected);
    os.monitors_set(0);
    // Not moved yet: the window of the external display is nowhere now, the laptop's is
    // still at its old spot.
    try expect_covers(&.{.{ .slot = 1, .rect = Rect.init(0, 1116, 1, 1) }});
    os.settle();
    try expect_covers(&.{.{ .slot = 0, .rect = Rect.init(1727, 1116, 1, 1) }});
    os.monitors_set(1);
    os.settle();
    // The external display returns to workspace 9, leaving its window parked again.
    try expect_covers(&connected);
}
