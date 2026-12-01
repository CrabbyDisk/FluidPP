const std = @import("std");

const rl = @import("raylib");
const rg = @import("raygui");

const style = @embedFile("style_genesis.rgs");

const WIDTH = 96;
const HEIGHT = 54;

const WINDOW_STATUS_BAR_HEIGHT = 24;
const WINDOW_CLOSE_BUTTON_SIZE = 18;
const CLOSE_TITLE_SIZE_DELTA_HALF = (WINDOW_STATUS_BAR_HEIGHT - WINDOW_CLOSE_BUTTON_SIZE) / 2;

const SCALE: f32 = 20.0;
const DT: f32 = 1.0 / 75.0;

const vecLen = std.simd.suggestVectorLength(f32).?;
const vec = @Vector(vecLen, f32);
const GridSimd = [HEIGHT][@divExact(WIDTH, vecLen)]vec;
const Grid = [HEIGHT][WIDTH]f32;

const boolVec = @Vector(vecLen, bool);
const BoolGrid = [HEIGHT]std.bit_set.Array(u8, WIDTH);
const BoolGridSimd = [HEIGHT][@divExact(WIDTH, vecLen)]boolVec;

fn calcDiv(div: *Grid, vel: *const MacGrid) void {
    for (div, 0..) |*row, y| {
        for (row, 0..) |*cell, x| {
            const left = vel.gridX[y][x];
            const right = vel.gridX[y][x + 1];
            const top = vel.gridY[y][x];
            const btm = vel.gridY[y + 1][x];
            cell.* = right - left + btm - top;
        }
    }
}

fn calcPressure(pressure: *GridSimd, divergence: *const GridSimd, walls: *const BoolGridSimd) void {
    const old = pressure.*;
    for (pressure, 0..) |*row, y| {
        for (row, 0..) |*chunk, x| {
            const topWall: boolVec = if (y == 0) @splat(true) else walls[y - 1][x];
            const topRow = if (y == 0) undefined else old[y - 1][x];
            const top = @select(f32, topWall, old[y][x], topRow);

            const btmWall: boolVec = if (y == HEIGHT - 1) @splat(true) else walls[y + 1][x];
            const btmRow = if (y == HEIGHT - 1) undefined else old[y + 1][x];
            const btm = @select(f32, btmWall, old[y][x], btmRow);

            const prevLastWall = if (x == 0) true else walls[y][x - 1][vecLen - 1];
            const leftWall = std.simd.shiftElementsRight(walls[y][x], 1, prevLastWall);

            const prevLast = if (x == 0) old[y][x][0] else old[y][x - 1][vecLen - 1];
            const leftRow = std.simd.shiftElementsRight(old[y][x], 1, prevLast);
            const left = @select(f32, leftWall, old[y][x], leftRow);

            const nextFirstWall = if (x == WIDTH / vecLen - 1) true else walls[y][x + 1][0];
            const rightWall = std.simd.shiftElementsLeft(walls[y][x], 1, nextFirstWall);

            const nextFirst = if (x == WIDTH / vecLen - 1) old[y][x][vecLen - 1] else old[y][x + 1][0];
            const rightRow = std.simd.shiftElementsLeft(old[y][x], 1, nextFirst);
            const right = @select(f32, rightWall, old[y][x], rightRow);

            chunk.* = (top + btm + right + left - divergence[y][x]) / @as(vec, @splat(4.0));
        }
    }
}

const MacGrid = struct {
    gridX: [HEIGHT][WIDTH + 1]f32,
    gridY: [HEIGHT + 1][WIDTH]f32,

    fn zeroes() MacGrid {
        return .{
            .gridX = @splat(@splat(0.0)),
            .gridY = @splat(@splat(0.0)),
        };
    }

    fn getCellPtrs(self: *MacGrid, x: f32, y: f32) struct { *f32, *f32 } {
        return .{
            &self.gridX[@round(y - 0.5)][@round(x)],
            &self.gridY[@round(y)][@round(x - 0.5)],
        };
    }

    /// X is 0 on the leftmost edge
    /// Y is 0 at the center of the topmost cell
    fn bilinearX(self: *const MacGrid, x: f32, y: f32) f32 {
        const truncX: usize = @trunc(x);
        const truncY: usize = @trunc(y);
        if (y >= HEIGHT - 1.0) {
            const left = self.gridX[HEIGHT - 1][truncX];
            const right = self.gridX[HEIGHT - 1][truncX + 1];
            return right * (x - @trunc(x)) + left * (1.0 - x + @trunc(x));
        } else {
            const topLeft = self.gridX[truncY][truncX];
            const topRight = self.gridX[truncY][truncX + 1];
            const btmLeft = self.gridX[truncY + 1][truncX];
            const btmRight = self.gridX[truncY + 1][truncX + 1];

            const top = topRight * (x - @trunc(x)) + topLeft * (1.0 - x + @trunc(x));
            const btm = btmRight * (x - @trunc(x)) + btmLeft * (1.0 - x + @trunc(x));
            return btm * (y - @trunc(y)) + top * (1.0 - y + @trunc(y));
        }
    }

    /// X is 0 at the center of the leftmost cell
    /// Y is 0 on the topmost edge
    fn bilinearY(self: *const MacGrid, x: f32, y: f32) f32 {
        const truncX: usize = @trunc(x);
        const truncY: usize = @trunc(y);
        if (x >= WIDTH - 1.0) {
            const top = self.gridY[truncY][WIDTH - 1];
            const btm = self.gridY[truncY + 1][WIDTH - 1];
            return btm * (y - @trunc(y)) + top * (1.0 - y + @trunc(y));
        } else {
            const topLeft = self.gridY[truncY][truncX];
            const topRight = self.gridY[truncY][truncX + 1];
            const btmLeft = self.gridY[truncY + 1][truncX];
            const btmRight = self.gridY[truncY + 1][truncX + 1];

            const top = topRight * (x - @trunc(x)) + topLeft * (1.0 - x + @trunc(x));
            const btm = btmRight * (x - @trunc(x)) + btmLeft * (1.0 - x + @trunc(x));
            return btm * (y - @trunc(y)) + top * (1.0 - y + @trunc(y));
        }
    }

    fn drawArrows(self: *MacGrid) void {
        for (0..HEIGHT) |y| {
            for (0..WIDTH) |x| {
                const xComp = 0.5 * (self.gridX[y][x] + self.gridX[y][x + 1]) * SCALE;
                const yComp = 0.5 * (self.gridY[y][x] + self.gridY[y + 1][x]) * SCALE;
                const xPos: f32 = (@as(f32, @floatFromInt(x)) + 0.5) * SCALE;
                const yPos: f32 = (@as(f32, @floatFromInt(y)) + 0.5) * SCALE;

                const angle = std.math.atan2(yComp, xComp);

                const tip = rl.Vector2{
                    .x = xPos + xComp,
                    .y = yPos + yComp,
                };

                rl.drawLineV(.{ .x = xPos, .y = yPos }, .{ .x = xPos + xComp, .y = yPos + yComp }, .black);
                rl.drawTriangle(
                    tip.add((rl.Vector2{ .x = 0.0, .y = -5.0 }).rotate(angle)),
                    tip.add((rl.Vector2{ .x = 0.0, .y = 5.0 }).rotate(angle)),
                    tip.add((rl.Vector2{ .x = 8.66, .y = 0.0 }).rotate(angle)),
                    .black,
                );
            }
        }
    }

    fn drawColor(self: *MacGrid) void {
        for (0..HEIGHT) |y| {
            for (0..WIDTH) |x| {
                const xComp = (self.gridX[y][x] + self.gridX[y][x + 1]);
                const yComp = (self.gridY[y][x] + self.gridY[y + 1][x]);
                const angle = std.math.atan2(yComp, xComp) + std.math.pi;

                const h6 = angle * 6.0 / std.math.tau;
                const r = @abs(h6 - 3.0) - 1.0;
                const g = 2.0 - @abs(h6 - 2.0);
                const b = 2.0 - @abs(h6 - 4.0);

                const color = rl.colorFromNormalized(.{
                    .x = std.math.clamp(r, 0.0, 1.0),
                    .y = std.math.clamp(g, 0.0, 1.0),
                    .z = std.math.clamp(b, 0.0, 1.0),
                    .w = std.math.clamp(@sqrt(@abs(xComp) + @abs(yComp)) * 0.5, 0.0, 1.0),
                });

                rl.drawRectangleV(.{ .x = @as(f32, @floatFromInt(x)) * SCALE, .y = @as(f32, @floatFromInt(y)) * SCALE }, .{ .x = SCALE, .y = SCALE }, color);
            }
        }
    }

    fn drawStreamlines(self: *MacGrid) void {
        for (0..HEIGHT) |y| {
            for (0..WIDTH) |x| {
                var xPos: f32 = @floatFromInt(x);
                xPos += 0.5;
                var yPos: f32 = @floatFromInt(y);
                yPos += 0.5;
                var length: f32 = 0.0;
                var points: [16]rl.Vector2 = undefined;
                const len = for (&points, 0..) |*point, count| {
                    if (length >= 5.0) {
                        break count;
                    }
                    point.* = rl.Vector2{ .x = xPos * SCALE, .y = yPos * SCALE };
                    const xComp = self.bilinearX(xPos, yPos - 0.5) * 0.5;
                    const yComp = self.bilinearY(xPos - 0.5, yPos) * 0.5;
                    length += @abs(xComp) + @abs(yComp);
                    xPos += xComp;
                    yPos += yComp;
                } else points.len;
                rl.drawLineStrip(points[0..len], .black);
            }
        }
    }
};

fn drawPressure(pressure: *const Grid) void {
    for (0..HEIGHT) |y| {
        for (0..WIDTH) |x| {
            const color = if (pressure[y][x] >= 0) rl.Color.blue else rl.Color.red;
            rl.drawRectangleV(
                .{ .x = @as(f32, @floatFromInt(x)) * SCALE, .y = @as(f32, @floatFromInt(y)) * SCALE },
                .{ .x = SCALE, .y = SCALE },
                color.alpha(10.0 * @abs(pressure[y][x])),
            );
        }
    }
}

fn project(vel: *MacGrid, pressure: *const Grid, walls: *const BoolGrid) void {
    for (&vel.gridX, 0..) |*row, y| {
        for (row, 0..) |*cell, x| {
            if (x == 0 or x == WIDTH or walls[y].isSet(x - 1) or walls[y].isSet(x)) continue;
            const left = pressure[y][x - 1];
            const right = pressure[y][x];
            cell.* -= right - left;
        }
    }
    for (&vel.gridY, 0..) |*row, y| {
        for (row, 0..) |*cell, x| {
            if (y == 0 or y == HEIGHT or walls[y - 1].isSet(x) or walls[y].isSet(x)) continue;
            const top = pressure[y - 1][x];
            const btm = pressure[y][x];
            cell.* -= btm - top;
        }
    }
}

fn advect(vel: *MacGrid) void {
    const old = vel.*;
    for (&vel.gridX, 0..) |*row, y| {
        for (row, 0..) |*cell, x| {
            if (cell.* == 0 or x == 0 or x == WIDTH) continue;

            const posX: f32 = @floatFromInt(x);
            const posY: f32 = @floatFromInt(y);

            const dX = old.gridX[y][x];
            const dY = blk: {
                const topLeft = old.gridY[y][x - 1];
                const topRight = old.gridY[y][x];
                const btmLeft = old.gridY[y + 1][x - 1];
                const btmRight = old.gridY[y + 1][x];
                break :blk (topLeft + topRight + btmLeft + btmRight) * 0.25;
            };

            const backX = posX - dX * DT;
            const backY = posY - dY * DT;
            cell.* = old.bilinearX(backX, backY);
        }
    }

    for (&vel.gridY, 0..) |*row, y| {
        for (row, 0..) |*cell, x| {
            if (cell.* == 0) continue;

            const posX: f32 = @floatFromInt(x);
            const posY: f32 = @floatFromInt(y);

            const dX = blk: {
                const btmLeft = old.gridX[y][x];
                const topLeft = old.gridX[y - 1][x];
                const btmRight = old.gridX[y][x + 1];
                const topRight = old.gridX[y - 1][x + 1];
                break :blk (topLeft + topRight + btmLeft + btmRight) * 0.25;
            };
            const dY = old.gridY[y][x];

            const backX = posX - dX * DT;
            const backY = posY - dY * DT;
            cell.* = old.bilinearY(backX, backY);
        }
    }
}

const Params = struct {
    const DrawMode = enum(i32) {
        arrows = 0,
        streamlines,
        color,
        arrowcolor,
        streamlinecolor,
    };
    const MouseMode = enum(i32) {
        push = 0,
        wall,
    };
    const HelpMenu = enum {
        draw_mode,
        mouse_mode,
        draw_perf,
        iterations,
        steps,
        blow,
    };
    x: f32 = 0.0,
    y: f32 = 0.0,
    moving: bool = false,
    drawMode: DrawMode = .streamlinecolor,
    mouseMode: MouseMode = .push,
    drawPerf: bool = true,
    helpMenu: ?HelpMenu = null,

    iterations: usize = 100,
    itersBox: i32 = 100,
    itersBoxEdit: bool = false,

    steps: usize = 1,
    stepsBox: i32 = 1,
    stepsEdit: bool = false,

    blow: f32 = 0.0,

    fn draw(self: *Params) void {
        _ = rg.panel(.init(self.x, self.y, 240, 240), "Controls");

        _ = rg.comboBox(.init(self.x + 8, self.y + 32, 180, 24), "Push fluid around;Place/remove walls", @ptrCast(&self.mouseMode));
        if (rg.button(.init(self.x + 210, self.y + 32, 24, 24), "#193#")) self.helpMenu = .mouse_mode;

        _ = rg.comboBox(.init(self.x + 8, self.y + 64, 180.0, 24.0), "Arrows;Streamlines;Color;Arrows and color;Streamlines and color", @ptrCast(&self.drawMode));
        if (rg.button(.init(self.x + 210, self.y + 64, 24, 24), "#193#")) self.helpMenu = .draw_mode;

        const iterationBox: rg.Result = @fromBackingInt(rg.spinner(.init(self.x + 8, self.y + 96, 120, 24), "", &self.itersBox, 1, 500, self.itersBoxEdit));
        if (rg.button(.init(self.x + 210, self.y + 96, 24, 24), "#193#")) self.helpMenu = .iterations;
        if (iterationBox == .pressed) {
            self.itersBoxEdit = !self.itersBoxEdit;
        }
        if (self.itersBox > 0 and self.itersBox <= 500) {
            self.iterations = @intCast(self.itersBox);
        }

        const stepsBox: rg.Result = @fromBackingInt(rg.spinner(.init(self.x + 8, self.y + 128, 120, 24), "", &self.stepsBox, 1, 20, self.stepsEdit));
        if (rg.button(.init(self.x + 210, self.y + 128, 24, 24), "#193#")) self.helpMenu = .steps;
        if (stepsBox == .pressed) {
            self.stepsEdit = !self.stepsEdit;
        }
        if (self.stepsBox > 0 and self.stepsBox <= 20) {
            self.steps = @intCast(self.stepsBox);
        }

        _ = rg.checkBox(.{ .x = self.x + 8, .y = self.y + 160, .width = 24, .height = 24 }, "Draw performance metrics", &self.drawPerf);
        if (rg.button(.init(self.x + 210, self.y + 160, 24, 24), "#193#")) self.helpMenu = .draw_perf;

        _ = rg.slider(.init(self.x + 8, self.y + 192, 180, 24), "", "", &self.blow, 0.0, 2.0);
        if (rg.button(.init(self.x + 210, self.y + 192, 24, 24), "#193#")) self.helpMenu = .blow;

        if (self.helpMenu) |menu| {
            const msg = switch (menu) {
                .draw_mode =>
                \\There are 3 available ways to represent the velocity. In the "Arrows" mode, there is an arrow drawn at the center of each cell.
                \\The direction of the arrow represents the direction of movement of the fluid and the length is proportional to the speed.
                \\In the "Streamlines" mode, a streamline is created at every cell center. A streamline can be interpreted as the trajectory
                \\of a fluid particle if the velocities were frozen in time. In the "Color" mode, every cell of the fluid is colored differently.
                \\The hue of the cell is based on the direction of the velocity at that point. Right is cyan, left is red, up is green and down is purple.
                \\There are 2 modes combining either arrows or streamlines with color coding since they don't conflict.
                ,
                .mouse_mode =>
                \\There are 2 modes for mouse interaction. In the "Push fluid around" mode, holding down the left mouse button and moving the mouse
                \\will apply a force on the fluid at the local position. This allows the user to create a disturbance in the fluid.
                \\In the "Place/remove walls" mode, pressing the left mouse button will cause a wall to be placed at the cursor position. The button
                \\doesn't have to be released to place multiple walls. Pressing the right mouse button will cause the wall at the cursor position to
                \\be removed. It behaves similarly to the placing action.
                ,
                .draw_perf =>
                \\This toggle enables the drawing of performance metrics. Performance metrics are mainly for optimization and development. The first
                \\number is the frame rate counter. It shows how many frames can be displayed per second. It should remain above 60 for a smooth experience.
                \\The second and third number are the time spent on simulation logic and the time spent on rendering respectively. The last number is the
                \\lowest recorded frame rate number. It can be reset by pressing the R key and it is used to measure the consistency of the performance.
                ,
                .iterations =>
                \\This controls the iteration count. This can be thought of as the precision of the simulation. The higher the iteration count is,
                \\the closer the simulation solver gets to the exact solution and the less error there is. Having a high iteration count makes the
                \\simulation run slower.
                ,
                .steps =>
                \\This controls the step count per frame. This can be thought of as how fast the simulation runs. A value of 1 means that 1 unit of
                \\simulation time passes for each frame. A value of 2 means that 2 units of simulation time pass for each frame, and so on.
                \\Increasing this value has a very large impact on the performance of the simulation and shouldn't need to be any higher than 10.
                ,
                .blow =>
                \\This controls the blow speed of the simulation. In the simulation, there is support for applying a constant force to make the fluid
                \\blow from left to right, like what would be found inside a wind tunnel.This can be used for testing the effect of obstacles on the
                \\fluid without having to manually apply a force every time.
                ,
            };
            if (rg.windowBox(.init(460, 160, 1000, 300), "Help Menu") == 1) self.helpMenu = null;
            _ = rg.label(.init(484, 168, 1000, 284), msg);
        }
    }
};

pub fn main(init: std.process.Init) !void {
    // Initialization
    //--------------------------------------------------------------------------------------
    const screenWidth = 800;
    const screenHeight = 450;

    rl.setConfigFlags(.{ .vsync_hint = true, .fullscreen_mode = true });
    rl.initWindow(screenWidth, screenHeight, "Fluid Sim");
    defer rl.closeWindow();

    rg.loadStyleFromMemory(style);
    rg.setStyle(.default, .text_line_spacing, 0);

    //--------------------------------------------------------------------------------------

    var vel: MacGrid = .zeroes();
    var div: Grid align(@alignOf(vec)) = @splat(@splat(0.0));
    var pressure: Grid align(@alignOf(vec)) = @splat(@splat(0.0));
    var wallGrid: BoolGrid = @splat(.empty);
    var lowest: i32 = std.math.maxInt(i32);
    const clock = std.Io.Clock.awake;

    var params: Params = .{};
    while (!rl.windowShouldClose()) {
        const pos = rl.getMousePosition();
        const delta = rl.getMouseDelta();
        if (params.moving) {
            params.x += delta.x;
            params.y += delta.y;
            if (rl.isMouseButtonReleased(.left)) {
                params.moving = false;
            }
        } else if (rl.checkCollisionPointRec(pos, .{ .x = params.x, .y = params.y, .width = 240, .height = 240 })) {
            if (rl.isMouseButtonPressed(.left) and rl.checkCollisionPointRec(pos, .{ .x = params.x, .y = params.y, .width = 240, .height = 24 })) params.moving = true;
        } else {
            switch (params.mouseMode) {
                .push => {
                    if (rl.isMouseButtonDown(.left)) {
                        const cellX, const cellY = vel.getCellPtrs(pos.x / SCALE, pos.y / SCALE);
                        cellX.* += delta.x / SCALE * 10.0;
                        cellY.* += delta.y / SCALE * 10.0;
                    }
                },
                .wall => {
                    if (rl.isMouseButtonDown(.left)) {
                        const x: usize = @round(pos.x / SCALE - 0.5);
                        const y: usize = @round(pos.y / SCALE - 0.5);
                        wallGrid[y].set(x);
                        vel.gridX[y][x] = 0;
                        vel.gridX[y][x + 1] = 0;
                        vel.gridY[y][x] = 0;
                        vel.gridY[y + 1][x] = 0;
                    }
                    if (rl.isMouseButtonDown(.right)) {
                        const x: usize = @round(pos.x / SCALE - 0.5);
                        const y: usize = @round(pos.y / SCALE - 0.5);
                        wallGrid[y].unset(x);
                    }
                },
            }
        }

        // Update
        //----------------------------------------------------------------------------------

        const updateStart = clock.now(init.io);
        for (&vel.gridX) |*row| {
            row[0] = params.blow;
            row[WIDTH] = params.blow;
        }
        for (0..@intCast(params.steps + 1)) |_| {
            calcDiv(&div, &vel);
            for (0..params.iterations + 1) |_| {
                calcPressure(@ptrCast(&pressure), @ptrCast(&div), @ptrCast(&wallGrid));
            }
            project(&vel, &pressure, &wallGrid);
            advect(&vel);
            pressure = @splat(@splat(0.0));
        }
        const updateTime = updateStart.untilNow(init.io, clock);
        //----------------------------------------------------------------------------------

        // Draw
        //----------------------------------------------------------------------------------
        rl.beginDrawing();
        defer rl.endDrawing();
        const drawStart = clock.now(init.io);

        rl.clearBackground(.white);
        switch (params.drawMode) {
            .arrows => {
                vel.drawArrows();
            },
            .arrowcolor => {
                vel.drawColor();
                vel.drawArrows();
            },
            .color => {
                vel.drawColor();
            },
            .streamlinecolor => {
                vel.drawColor();
                vel.drawStreamlines();
            },
            .streamlines => {
                vel.drawStreamlines();
            },
        }
        for (wallGrid, 0..) |row, y| {
            var iter = row.iterator(.{});
            while (iter.next()) |x| {
                rl.drawRectangleV(
                    .{ .x = @as(f32, @floatFromInt(x)) * SCALE, .y = @as(f32, @floatFromInt(y)) * SCALE },
                    .{ .x = SCALE, .y = SCALE },
                    .black,
                );
            }
        }

        const drawTime = drawStart.untilNow(init.io, clock);

        const fps = rl.getFPS();
        if (rl.isKeyPressed(.r)) {
            lowest = std.math.maxInt(i32);
        }
        if (fps < lowest) {
            lowest = fps;
        }
        if (params.drawPerf) {
            rl.drawFPS(10, 0);
            {
                var buf: [16]u8 = std.mem.zeroes([16]u8);
                var writer = std.Io.Writer.fixed(&buf);
                try updateTime.format(&writer);
                rl.drawText(@ptrCast(&buf), 10, 30, 20, .red);
            }
            {
                var buf: [16]u8 = std.mem.zeroes([16]u8);
                var writer = std.Io.Writer.fixed(&buf);
                try drawTime.format(&writer);
                rl.drawText(@ptrCast(&buf), 10, 60, 20, .red);
            }
            {
                var buf: [16]u8 = std.mem.zeroes([16]u8);
                const end = std.fmt.printInt(&buf, lowest, 10, .lower, .{});
                rl.drawText(@ptrCast(buf[0..end]), 10, 90, 20, .red);
            }
        }
        params.draw();

        //----------------------------------------------------------------------------------
    }
}
