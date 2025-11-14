const std = @import("std");
const Tokeziner = @import("Tokenizer.zig");
const Parser = @import("Parser.zig");
const Interpreter = @import("Interpreter.zig");
const Statement = @import("Statement.zig").Statement;
const Report = @import("Report.zig");
const Args = @import("Args.zig");
const vaxis = @import("vaxis");
const Env = @import("Env.zig");
const Value = @import("Value.zig").Value;
const StoppableThread = @import("zig_kit").StoppableThread;
const IntervalTask = @import("IntervalTask.zig");

pub fn main() !u8 {
    var da_state: std.heap.DebugAllocator(.{}) = .init;
    defer if (da_state.deinit() == .leak) @panic("Memory leak detected");
    const allocator: std.mem.Allocator = da_state.allocator();

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer: std.fs.File.Writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout: *std.Io.Writer = &stdout_writer.interface;
    defer stdout.flush() catch {};

    var stderr_buf: [1024]u8 = undefined;
    var stderr_writer: std.fs.File.Writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr: *std.Io.Writer = &stderr_writer.interface;
    defer stderr.flush() catch {};

    const args: Args = try Args.parse(stderr) orelse return 1;

    const file_content: [:0]const u8 = blk: {
        const file: std.fs.File = try std.fs.cwd().openFile(args.file_path, .{ .mode = .read_only });
        var file_reader_buf: [1024]u8 = undefined;
        var file_reader: std.fs.File.Reader = file.reader(&file_reader_buf);

        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(allocator);
        try file_reader.interface.appendRemaining(allocator, &buffer, .unlimited);
        break :blk try buffer.toOwnedSliceSentinel(allocator, 0);
    };
    defer allocator.free(file_content);

    var report: Report = .{ .src_name = args.file_path, .src = file_content, .stderr = stderr };

    var tokenizer: Tokeziner = .init(file_content, &report);
    const tokens: []const Tokeziner.Token = try tokenizer.getTokens(allocator);
    defer allocator.free(tokens);
    if (tokenizer.was_invalid_token) return 1;

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena_allocator: std.mem.Allocator = arena_state.allocator();

    var parser: Parser = .init(arena_allocator, file_content, tokens, &report);
    const statements: []const Statement = try parser.parseLeaky();
    if (parser.had_error) return 1;

    var env_mutex: std.Thread.Mutex = .{};
    var env: Env = .init(allocator, .{ .mutex = &env_mutex });
    defer env.deinit();

    // Define builtin  functions.
    const clock_fn: *Value.Func = try allocator.create(Value.Func);
    clock_fn.* = .{ .params = &.{}, .body = &.{}, .call = struct {
        fn f(_: *Interpreter, _: *Env, _: []const Statement) !Value {
            return .{ .number = @floatFromInt(std.time.milliTimestamp()) };
        }
    }.f };
    env.define("clock", .{ .func = clock_fn }) catch |err| switch (err) {
        error.NameAlreadyDefined => unreachable,
        error.OutOfMemory => return error.OutOfMemory,
    };

    var interpreter: Interpreter = try .init(allocator, file_content, &stdout_buf, &report);
    try interpreter.interpret(&env, statements);
    defer interpreter.deinit();

    const tasks_count: usize = blk: {
        var count: usize = 0;
        for (tokens) |token| if (token.tag == .keyword_task) {
            count += 1;
        };
        break :blk count;
    };
    var tasks: std.ArrayList(Value.Task) = blk: {
        var result: std.ArrayList(Value.Task) = try .initCapacity(allocator, tasks_count);
        var env_entries_iter = env.values.iterator();
        while (env_entries_iter.next()) |env_entry|
            if (env_entry.value_ptr.*) |v| switch (v) {
                .task => |t| result.appendAssumeCapacity(t.*),
                else => {},
            };
        break :blk result;
    };
    defer tasks.deinit(allocator);
    // TODO: Gross hack here. Cast to *IntervalTask.
    defer for (tasks.items) |task| allocator.destroy(@as(*IntervalTask, @ptrCast(@alignCast(task.ctx))));

    if (args.tui_mode)
        try runTui(allocator, file_content, &report, &env, tasks.items);

    try stdout.print("Enter 'q' to quit\n", .{});
    try stdout.flush();

    // Run task threads.
    var task_threads: std.ArrayList(StoppableThread) = try .initCapacity(allocator, tasks_count);
    defer task_threads.deinit(allocator);
    defer for (task_threads.items) |*task_thread| task_thread.stop();
    for (tasks.items) |task| {
        task_threads.appendAssumeCapacity(.{});
        const thread: *StoppableThread = &task_threads.items[task_threads.items.len - 1];
        try thread.start(Value.Task.worker, .{ task, allocator, thread, &env, file_content, &report });
    }

    var stdin_buf: [24]u8 = undefined;
    var stdin: std.fs.File.Reader = std.fs.File.stdin().reader(&stdin_buf);
    var read_byte: [1]u8 = undefined;
    while (true) {
        _ = try stdin.interface.readSliceShort(&read_byte);
        if (read_byte[0] == 'q')
            break;
    }

    return 0;
}

fn runTui(allocator: std.mem.Allocator, src: [:0]const u8, report: *Report, env: *Env, tasks: []const Value.Task) !void {
    var tty_buf: [1024]u8 = undefined;
    var tty = try vaxis.Tty.init(&tty_buf);
    defer tty.deinit();
    const tty_writer = tty.writer();

    var stdout_buf: [1024]u8 = undefined;

    var vx = try vaxis.init(allocator, .{
        .kitty_keyboard_flags = .{ .report_events = true },
    });
    defer vx.deinit(allocator, tty.writer());

    var loop: vaxis.Loop(union(enum) {
        key_press: vaxis.Key,
        winsize: vaxis.Winsize,
        table_upd,
    }) = .{ .tty = &tty, .vaxis = &vx };
    try loop.init();
    try loop.start();
    defer loop.stop();

    const active_bg: vaxis.Cell.Color = .{ .rgb = .{ 64, 128, 255 } };
    const selected_bg: vaxis.Cell.Color = .{ .rgb = .{ 32, 64, 255 } };

    var table: vaxis.widgets.Table.TableContext = .{
        .active = true,
        .active_bg = active_bg,
        .active_fg = .{ .rgb = .{ 0, 0, 0 } },
        .row_bg_1 = .{ .rgb = .{ 8, 8, 8 } },
        .selected_bg = selected_bg,
        .header_names = .{ .custom = &.{"Task"} },
    };
    defer if (table.sel_rows) |rows| allocator.free(rows);

    var event_arena = std.heap.ArenaAllocator.init(allocator);
    defer event_arena.deinit();
    while (true) {
        defer _ = event_arena.reset(.retain_capacity);
        defer tty_writer.flush() catch {};
        const event = loop.nextEvent();

        switch (event) {
            .key_press => |key| keyEvt: {
                // Close the Program.
                if (key.matches('c', .{ .ctrl = true })) {
                    break;
                }

                // Refresh the Screen.
                if (key.matches('l', .{ .ctrl = true })) {
                    vx.queueRefresh();
                    break :keyEvt;
                }

                // Change Row
                if (key.matchesAny(&.{ vaxis.Key.up, 'k' }, .{})) table.row -|= 1;
                if (key.matchesAny(&.{ vaxis.Key.down, 'j' }, .{})) table.row +|= 1;

                // Change Column
                if (key.matchesAny(&.{ vaxis.Key.left, 'h' }, .{})) table.col -|= 1;
                if (key.matchesAny(&.{ vaxis.Key.right, 'l' }, .{})) table.col +|= 1;

                // Select/Unselect Row
                if (key.matches(vaxis.Key.space, .{})) {
                    const rows = table.sel_rows orelse createRows: {
                        table.sel_rows = try allocator.alloc(u16, 1);
                        break :createRows table.sel_rows.?;
                    };
                    var rows_list = std.ArrayList(u16).fromOwnedSlice(rows);
                    for (rows_list.items, 0..) |row, idx| {
                        if (row != table.row) continue;
                        _ = rows_list.orderedRemove(idx);
                        break;
                    } else try rows_list.append(allocator, table.row);
                    table.sel_rows = try rows_list.toOwnedSlice(allocator);
                }
                if (key.matches(vaxis.Key.enter, .{}) or key.matches('j', .{ .ctrl = true })) {
                    var interpreter: Interpreter = try .init(allocator, src, &stdout_buf, report);
                    try interpreter.interpret(env, tasks[table.row].statements);
                    defer interpreter.deinit();
                }
            },
            .winsize => |ws| try vx.resize(allocator, tty.writer(), ws),
            else => {},
        }

        // TODO: What is even this?
        // loop.postEvent(.table_upd);

        const window: vaxis.Window = vx.window();
        window.clear();

        const middle_bar = window.child(.{
            .x_off = 0,
            .y_off = window.height / 6,
            .width = window.width,
            .height = window.height - (window.height / 6 + 1),
        });
        if (tasks.len > 0)
            try vaxis.widgets.Table.drawTable(event_arena.allocator(), middle_bar, tasks, &table);

        // Render.
        try vx.render(tty_writer);
    }
}
