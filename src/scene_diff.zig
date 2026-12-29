// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const Scene = model.Scene;
const Build = model.Build;
const Entry = model.Entry;
const Node = model.Node;
const alike = model.alike;

const nearby = 8;
const hash_slots = 1024;

pub fn compare(s: *Scene) void {
    var walk = Walk.start(s);
    while (true) {
        const skipped = walk.skip();
        walk.gatherSkipped(skipped);
        walk.old_at += skipped[0];
        walk.new_at += skipped[1];
        walk.comparePanes();
        if (walk.old_at >= walk.old.len and walk.new_at >= walk.new.len) return;
        walk.old_at += 1;
        walk.new_at += 1;
    }
}

const Walk = struct {
    s: *Scene,
    was: *const Build,
    is: *const Build,
    old: []const Entry,
    new: []const Entry,
    tail: [2]usize,
    old_at: usize = 0,
    new_at: usize = 0,
    pane_at: [2]usize = .{ 0, 0 },
    places: [hash_slots]u32 = @splat(0),
    placed: bool = false,

    fn start(s: *Scene) Walk {
        const old = s.before.items.items;
        const new = s.now.items.items;
        var w: Walk = .{
            .s = s,
            .was = &s.before,
            .is = &s.now,
            .old = old,
            .new = new,
            .tail = .{ old.len, new.len },
        };
        while (w.tail[0] > 0 and w.tail[1] > 0) {
            if (!w.same(w.tail[0] - 1, w.tail[1] - 1)) break;
            w.tail[0] -= 1;
            w.tail[1] -= 1;
        }
        return w;
    }

    fn same(w: *const Walk, old_index: usize, new_index: usize) bool {
        return alike(w.was, w.is, w.old[old_index], w.new[new_index]);
    }

    fn skip(w: *Walk) [2]usize {
        const rest = [2]usize{ w.tail[0] -| w.old_at, w.tail[1] -| w.new_at };
        if (rest[0] == 0 or rest[1] == 0) return rest;
        if (w.nearMatch(rest)) |found| return found;
        return w.backUp(w.hashMatch() orelse rest);
    }

    fn nearMatch(w: *const Walk, rest: [2]usize) ?[2]usize {
        for (0..nearby) |far| {
            for (0..far + 1) |taken| {
                const dropped = far - taken;
                if (dropped >= rest[0] or taken >= rest[1]) continue;
                if (w.same(w.old_at + dropped, w.new_at + taken)) return .{ dropped, taken };
            }
        }
        return null;
    }

    fn hashMatch(w: *Walk) ?[2]usize {
        if (!w.placed) w.place();
        for (w.new[w.new_at..w.tail[1]], w.new_at..) |entry, new_index| {
            const old_index: usize = w.places[slot(entry.hash)];
            if (old_index < w.old_at) continue;
            if (!alike(w.was, w.is, w.old[old_index], entry)) continue;
            return .{ old_index - w.old_at, new_index - w.new_at };
        }
        return null;
    }

    fn place(w: *Walk) void {
        w.placed = true;
        var at = w.tail[0];
        while (at > w.old_at) {
            at -= 1;
            w.places[slot(w.old[at].hash)] = @intCast(at);
        }
    }

    fn backUp(w: *const Walk, found: [2]usize) [2]usize {
        var skipped = found;
        while (skipped[0] > 0 and skipped[1] > 0) {
            if (!w.same(w.old_at + skipped[0] - 1, w.new_at + skipped[1] - 1)) break;
            skipped[0] -= 1;
            skipped[1] -= 1;
        }
        return skipped;
    }

    fn gatherSkipped(w: *Walk, skipped: [2]usize) void {
        w.gatherEntries(w.was, w.old[w.old_at..][0..skipped[0]]);
        w.gatherEntries(w.is, w.new[w.new_at..][0..skipped[1]]);
    }

    fn gatherEntries(w: *Walk, build: *const Build, list: []const Entry) void {
        const all = build.nodes.items;
        for (list) |e| {
            const n = build.node(e.group);
            w.s.gather(w.s.shown(all, e.group, n.delta, n.mask, e.bounds));
        }
    }

    fn comparePanes(w: *Walk) void {
        while (true) {
            const old_pane = w.nextPane(w.was, 0, w.old_at);
            const new_pane = w.nextPane(w.is, 1, w.new_at);
            if (old_pane == null and new_pane == null) return;
            const both = old_pane != null and new_pane != null;
            if (both and alike(w.was, w.is, old_pane.?, new_pane.?)) continue;
            w.gatherPane(w.was, old_pane);
            w.gatherPane(w.is, new_pane);
        }
    }

    fn nextPane(w: *Walk, build: *const Build, side: usize, last: usize) ?Entry {
        const all = build.nodes.items;
        while (w.pane_at[side] < all.len) {
            const at = w.pane_at[side];
            const n = &all[at];
            if (n.item_first > last) return null;
            w.pane_at[side] += 1;
            if (n.hasBackdrop()) return .{
                .bounds = n.area orelse zui.Rect{},
                .hash = n.hash,
                .first = 0,
                .count = 0,
                .group = @intCast(at),
            };
        }
        return null;
    }

    fn gatherPane(w: *Walk, build: *const Build, pane: ?Entry) void {
        const e = pane orelse return;
        const n = build.node(e.group);
        if (n.mask) |m| w.s.gather(build.coverage(n, m, w.s.scale)) else w.s.whole = true;
    }
};

fn slot(hash: u64) u10 {
    return @truncate(hash);
}
