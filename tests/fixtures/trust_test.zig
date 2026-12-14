const std = @import("std");
const testing = std.testing;
const Bundle = std.crypto.Certificate.Bundle;
const flight = @import("trust_flight.zig");

const r1_pem = @embedFile("trust-certs/r1.pem");
const r2_pem = @embedFile("trust-certs/r2.pem");

fn now() std.Io.Timestamp {
    return std.Io.Clock.real.now(testing.io);
}

/// A trust root, `trust` in a tmp dir, laid out as ca-certs installs it: each `current` a symlink to a
/// store beside it.
const Root = struct {
    tmp: testing.TmpDir,
    path_buf: [128]u8 = undefined,

    fn init() Root {
        return .{ .tmp = testing.tmpDir(.{}) };
    }

    fn deinit(root: *Root) void {
        root.tmp.cleanup();
    }

    /// `trust/<build>/current` as a symlink to a store holding `files`.
    fn build(root: *Root, build_dir: []const u8, files: flight.StoreFiles) !void {
        const io = testing.io;
        var buf: [128]u8 = undefined;
        var store = try root.tmp.dir.createDirPathOpen(io, try std.fmt.bufPrint(&buf, "trust/{s}/store", .{build_dir}), .{});
        defer store.close(io);
        try flight.writeStore(store, io, files);
        try root.tmp.dir.symLink(io, "store", try std.fmt.bufPrint(&buf, "trust/{s}/current", .{build_dir}), .{});
    }

    /// `rescanMacAt` into `cb` with this root.
    fn rescan(root: *Root, cb: *Bundle) !void {
        const path = try std.fmt.bufPrint(&root.path_buf, ".zig-cache/tmp/{s}/trust", .{&root.tmp.sub_path});
        try cb.rescanMacAt(testing.allocator, testing.io, now(), path);
    }
};

test "mac_rescan_at_absent_root" {
    var root: Root = .init();
    defer root.deinit();
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try root.rescan(&cb);
    try testing.expectEqual(Bundle.Trust.upstream, cb.trust);
    try testing.expect(cb.map.count() > 0);
}

test "mac_rescan_at_absent_root_again" {
    var root: Root = .init();
    defer root.deinit();
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try root.rescan(&cb);
    try testing.expectEqual(Bundle.Trust.upstream, cb.trust);
}

test "mac_rescan_at_present_root" {
    var root: Root = .init();
    defer root.deinit();
    try root.build("system", .{ .keychain = r1_pem, .bundle = r2_pem });
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try root.rescan(&cb);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 2), cb.map.count());
}

test "mac_rescan_at_uid_root" {
    var root: Root = .init();
    defer root.deinit();
    try root.build("system", .{ .keychain = r1_pem });
    var buf: [32]u8 = undefined;
    try root.build(try std.fmt.bufPrint(&buf, "uid/{d}", .{std.c.getuid()}), .{});
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try root.rescan(&cb);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
}

test "mac_rescan_at_broken_root" {
    var root: Root = .init();
    defer root.deinit();
    try root.build("system", .{ .format = "mavergreen-trust 2\n", .keychain = r1_pem });
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try testing.expectError(error.TrustStoreBroken, root.rescan(&cb));
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
}

fn putU32(list: *std.ArrayList(u8), gpa: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    try list.appendSlice(gpa, &b);
}

/// A keychain file whose one certificate table lists three record slots but holds one record: an empty
/// slot, a deleted one (unaligned offset), then the certificate. record_count (1) counts records,
/// not slots, as a keychain that has had certificates deleted does.
fn sparseKeychain(gpa: std.mem.Allocator, der: []const u8) ![]u8 {
    var k: std.ArrayList(u8) = .empty;
    errdefer k.deinit(gpa);
    try k.appendSlice(gpa, "kych");
    for ([_]u32{ 0x00010000, 20, 20, 0 }) |v| try putU32(&k, gpa, v); // version, header_size, schema_offset, auth_offset
    for ([_]u32{ 0, 1, 12 }) |v| try putU32(&k, gpa, v); // schema_size, table_count, table offset
    // table header: table_size, X509_CERTIFICATE, record_count 1, records, indexes, free list, 3 slots
    for ([_]u32{ 0, 0x80001000, 1, 0, 0, 0, 3 }) |v| try putU32(&k, gpa, v);
    for ([_]u32{ 0, 1, 28 + 12 }) |v| try putU32(&k, gpa, v);
    try putU32(&k, gpa, @intCast(60 + der.len)); // record_size
    for (0..3) |_| try putU32(&k, gpa, 0);
    try putU32(&k, gpa, @intCast(der.len)); // cert_size
    for (0..10) |_| try putU32(&k, gpa, 0);
    try k.appendSlice(gpa, der);
    return k.toOwnedSlice(gpa);
}

test "keychain_sparse_records" {
    const gpa = testing.allocator;
    const begin = "-----BEGIN CERTIFICATE-----";
    const b = std.mem.indexOf(u8, r1_pem, begin).? + begin.len;
    const e = std.mem.indexOf(u8, r1_pem, "-----END CERTIFICATE-----").?;
    var b64: std.ArrayList(u8) = .empty;
    defer b64.deinit(gpa);
    for (r1_pem[b..e]) |c| if (!std.ascii.isWhitespace(c)) try b64.append(gpa, c);
    const der = try gpa.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64.items));
    defer gpa.free(der);
    try std.base64.standard.Decoder.decode(der, b64.items);

    const keychain = try sparseKeychain(gpa, der);
    defer gpa.free(keychain);
    var cb: Bundle = .empty;
    defer cb.deinit(gpa);
    try cb.addKeychain(gpa, keychain, std.Io.Clock.real.now(testing.io).toSeconds());
    try testing.expectEqual(1, cb.map.count());
}
