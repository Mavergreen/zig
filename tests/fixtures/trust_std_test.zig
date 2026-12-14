const std = @import("std");
const testing = std.testing;
const Bundle = std.crypto.Certificate.Bundle;
const flight = @import("trust_flight.zig");

const Certificate = std.crypto.Certificate;

const r1_pem = @embedFile("trust-certs/r1.pem");
const r2_pem = @embedFile("trust-certs/r2.pem");
const i1_pem = @embedFile("trust-certs/i1.pem");
const leaf_r1_pem = @embedFile("trust-certs/leaf-r1.pem");
const shadow_a_pem = @embedFile("trust-extra/shadow-a.pem");
const shadow_b_pem = @embedFile("trust-extra/shadow-b.pem");
const leaf_shadow_a_pem = @embedFile("trust-extra/leaf-shadow-a.pem");
const leaf_shadow_b_pem = @embedFile("trust-extra/leaf-shadow-b.pem");
const expired_root_pem = @embedFile("trust-extra/expired-root.pem");
const ed448_root_pem = @embedFile("trust-extra/ed448-root.pem");
const host = "trust-case.test";

fn verifyLeafR1(cb: ?*Bundle, host_name: ?[]const u8) !flight.Verdict {
    const gpa = testing.allocator;
    const chain = try flight.derChainFromPem(gpa, leaf_r1_pem);
    defer flight.freeChain(gpa, chain);
    const ca: flight.CaMode = if (cb) |b| .{ .bundle = b } else .no_verification;
    return flight.verifyChain(gpa, testing.io, chain, host_name, ca, null);
}

fn bundleOf(gpa: std.mem.Allocator, pem_path: ?[]const u8) !Bundle {
    var cb: Bundle = .empty;
    errdefer cb.deinit(gpa);
    if (pem_path) |p|
        try cb.addCertsFromFilePath(gpa, testing.io, std.Io.Clock.real.now(testing.io), std.Io.Dir.cwd(), p);
    return cb;
}

test "flight_calibrates" {
    try testing.expectEqual(flight.Verdict.accept, try verifyLeafR1(null, host));
}

test "bundle_root_accepts" {
    var cb = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer cb.deinit(testing.allocator);
    try testing.expectEqual(flight.Verdict.accept, try verifyLeafR1(&cb, host));
}

test "no_anchor_untrusted" {
    var cb = try bundleOf(testing.allocator, null);
    defer cb.deinit(testing.allocator);
    try testing.expectEqualDeep(flight.Verdict{ .untrusted = error.TlsCertificateNotVerified }, try verifyLeafR1(&cb, host));
}

test "host_mismatch_untrusted" {
    var cb = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer cb.deinit(testing.allocator);
    try testing.expectEqualDeep(flight.Verdict{ .untrusted = error.CertificateHostMismatch }, try verifyLeafR1(&cb, "other.test"));
}

// The compiled store: each test writes one with flight.writeStore and loads it by path.

fn now() std.Io.Timestamp {
    return std.Io.Clock.real.now(testing.io);
}

/// Writes `files` as a store in a fresh tmp dir and loads it into `cb` by its relative path.
fn loadStore(cb: *Bundle, files: flight.StoreFiles) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "store", .default_dir);
    var store = try tmp.dir.openDir(testing.io, "store", .{});
    defer store.close(testing.io);
    try flight.writeStore(store, testing.io, files);
    const path = ".zig-cache/tmp/" ++ tmp.sub_path ++ "/store";
    return Bundle.loadCompiledTrust(cb, testing.allocator, testing.io, now(), path);
}

fn expectLoads(files: flight.StoreFiles) !void {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, files);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
}

fn expectBroken(files: flight.StoreFiles) !void {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try testing.expectError(error.TrustStoreBroken, loadStore(&cb, files));
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
}

/// The DER of the one certificate in `pem`. Free with testing.allocator.
fn derOf(pem: []const u8) ![]u8 {
    const chain = try flight.derChainFromPem(testing.allocator, pem);
    defer testing.allocator.free(chain);
    errdefer for (chain) |d| testing.allocator.free(d);
    try testing.expectEqual(@as(usize, 1), chain.len);
    return chain[0];
}

/// One PEM block holding `der_bytes`. Free with testing.allocator.
fn pemOf(der_bytes: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const begin = "-----BEGIN CERTIFICATE-----\n";
    const end = "\n-----END CERTIFICATE-----\n";
    const out = try testing.allocator.alloc(u8, begin.len + enc.calcSize(der_bytes.len) + end.len);
    @memcpy(out[0..begin.len], begin);
    _ = enc.encode(out[begin.len..][0..enc.calcSize(der_bytes.len)], der_bytes);
    @memcpy(out[out.len - end.len ..], end);
    return out;
}

fn hexDigest(comptime Hash: type, pem: []const u8) ![Hash.digest_length * 2]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    var digest: [Hash.digest_length]u8 = undefined;
    Hash.hash(d, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn sha256Line(pem: []const u8) ![7 + 64]u8 {
    return ("sha256 ".* ++ try hexDigest(std.crypto.hash.sha2.Sha256, pem));
}

/// `verifyAnchor` of the one certificate in `pem` against `cb`, the anchor's DER discarded.
fn verifyAnchorOf(cb: *const Bundle, pem: []const u8) !void {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    const subject = try (Certificate{ .buffer = d, .index = 0 }).parse();
    _ = try cb.verifyAnchor(subject, now().toSeconds());
}

fn subjectOf(pem: []const u8, buf: []u8) ![]const u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    const subject = (try (Certificate{ .buffer = d, .index = 0 }).parse()).subject();
    @memcpy(buf[0..subject.len], subject);
    return buf[0..subject.len];
}

test "format_exact_line" {
    for ([_][]const u8{ "mavergreen-trust 1", "mavergreen-trust 1\n", "mavergreen-trust 1\nmore\n" }) |f|
        try expectLoads(.{ .format = f });
    for ([_][]const u8{ "mavergreen-trust 1\r\n", "mavergreen-trust 10\n", "mavergreen-trust 2\n", "" }) |f|
        try expectBroken(.{ .format = f });
    try expectBroken(.{ .format = null });
}

test "deny_lines_accepted" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "# c\n\n" ++ try sha256Line(r1_pem) ++ "\nsha1 " ++ try hexDigest(std.crypto.hash.Sha1, i1_pem);
    try loadStore(&cb, .{ .deny = deny });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.deny_sha256.count());
    try testing.expectEqual(@as(u32, 1), cb.deny_sha1.count());
}

test "deny_lines_malformed" {
    const r1_hex = try hexDigest(std.crypto.hash.sha2.Sha256, r1_pem);
    var upper = r1_hex;
    for (&upper) |*c| c.* = std.ascii.toUpper(c.*);
    const i1_sha1 = try hexDigest(std.crypto.hash.Sha1, i1_pem);
    const lines = [_][]const u8{
        " \n",
        " # x\n",
        "sha256 " ++ upper ++ "\n",
        "sha256 " ++ r1_hex ++ " \n",
        "sha256 " ++ r1_hex ++ "\r\n",
        "sha1 " ++ i1_sha1[0..39] ++ "\n",
        "sha384 " ++ r1_hex ++ r1_hex[0..32] ++ "\n",
    };
    for (lines) |line| try expectBroken(.{ .deny = line });
    try expectBroken(.{ .deny = null });
}

test "anchors_union_and_text_between" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = r1_pem, .bundle = "junk\n" ++ r2_pem ++ "\nmore junk\n" });
    try testing.expectEqual(@as(u32, 2), cb.map.count());
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
}

test "empty_anchor_files_no_anchors" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{});
    try testing.expectEqual(@as(u32, 0), cb.map.count());
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
}

test "missing_keychain_anchors_broken" {
    try expectBroken(.{ .keychain = null, .bundle = r1_pem });
}

test "missing_bundle_anchors_broken" {
    try expectBroken(.{ .keychain = r1_pem, .bundle = null });
}

test "anchor_file_is_directory_broken" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "store", .default_dir);
    var store = try tmp.dir.openDir(testing.io, "store", .{});
    defer store.close(testing.io);
    try flight.writeStore(store, testing.io, .{ .bundle = null });
    try store.createDir(testing.io, "bundle-anchors.pem", .default_dir);
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const path = ".zig-cache/tmp/" ++ tmp.sub_path ++ "/store";
    try testing.expectError(error.TrustStoreBroken, Bundle.loadCompiledTrust(&cb, testing.allocator, testing.io, now(), path));
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
}

test "garbled_der_broken" {
    try expectBroken(.{ .keychain = r1_pem ++ "-----BEGIN CERTIFICATE-----\nbm90IGEgY2VydGlmaWNhdGUK\n-----END CERTIFICATE-----\n" });
}

test "truncated_der_broken" {
    const d = try derOf(r1_pem);
    defer testing.allocator.free(d);
    const pem = try pemOf(d[0 .. d.len - 10]);
    defer testing.allocator.free(pem);
    try expectBroken(.{ .keychain = pem });
}

test "missing_end_marker_broken" {
    try expectBroken(.{ .keychain = r1_pem[0 .. std.mem.find(u8, r1_pem, "-----END").? ] });
}

test "bad_base64_broken" {
    try expectBroken(.{ .keychain = "-----BEGIN CERTIFICATE-----\nMIIB4T*CCAYeg\n-----END CERTIFICATE-----\n" });
}

test "trailing_bytes_after_cert_broken" {
    const d = try derOf(r1_pem);
    defer testing.allocator.free(d);
    const extended = try std.mem.concat(testing.allocator, u8, &.{ d, &.{ 0x05, 0x00 } });
    defer testing.allocator.free(extended);
    const pem = try pemOf(extended);
    defer testing.allocator.free(pem);
    try expectBroken(.{ .keychain = pem });
}

test "denied_anchor_dropped_at_load" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .bundle = r2_pem, .deny = &deny });
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(?u32, null), cb.find(try subjectOf(r1_pem, &buf)));
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "denied_anchor_cannot_shadow" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(shadow_a_pem);
    try loadStore(&cb, .{ .keychain = shadow_a_pem ++ shadow_b_pem, .deny = &deny });
    try verifyAnchorOf(&cb, leaf_shadow_b_pem);
}

test "denied_anchor_reached_past_shadow" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(shadow_a_pem);
    try loadStore(&cb, .{ .keychain = shadow_a_pem ++ shadow_b_pem, .deny = &deny });
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_shadow_a_pem));
}

test "ed448_anchor_skipped_store_works" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = ed448_root_pem ++ r1_pem });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try testing.expectEqual(flight.Verdict.accept, try verifyLeafR1(&cb, host));
}

test "expired_anchor_skipped_not_broken" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = expired_root_pem ++ r1_pem });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
}

test "unusable_but_well_formed_skipped" {
    const d = try derOf(r1_pem);
    defer testing.allocator.free(d);
    const der = Certificate.der;
    const cert = try der.Element.parse(d, 0);
    const tbs = try der.Element.parse(d, cert.slice.start);
    const sig_algo = try der.Element.parse(d, tbs.slice.end);
    const oid = try der.Element.parse(d, sig_algo.slice.start);
    try testing.expectEqual(der.Tag.object_identifier, oid.identifier.tag);
    d[oid.slice.end - 1] = 0x7f; // ecdsa-with-SHA256 becomes 1.2.840.10045.4.3.127, which Zig does not know
    try testing.expectError(error.CertificateHasUnrecognizedObjectId, (Certificate{ .buffer = d, .index = 0 }).parse());
    const pem = try pemOf(d);
    defer testing.allocator.free(pem);
    const keychain = try std.mem.concat(testing.allocator, u8, &.{ pem, r2_pem });
    defer testing.allocator.free(keychain);

    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = keychain });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(?u32, null), cb.find(try subjectOf(r1_pem, &buf)));
}

test "os_bundle_loads" {
    const os_bundle = std.Io.Dir.cwd().readFileAlloc(testing.io, "os-bundle.pem", testing.allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => |e| return e,
    };
    defer testing.allocator.free(os_bundle);
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .bundle = os_bundle });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expect(cb.map.count() > 50);
}

test "broken_load_is_empty_and_refuses" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try testing.expectError(error.TrustStoreBroken, loadStore(&cb, .{ .format = "mavergreen-trust 2\n", .keychain = r1_pem }));
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
    try testing.expectError(error.TrustStoreBroken, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "reload_clears_previous" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = r1_pem });
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try testing.expectError(error.TrustStoreBroken, loadStore(&cb, .{ .keychain = r1_pem, .deny = null }));
    try testing.expectEqual(@as(u32, 0), cb.map.count());
    try testing.expectEqual(@as(usize, 0), cb.bytes.items.len);
    try loadStore(&cb, .{ .keychain = r2_pem });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
}

test "empty_is_unset" {
    try testing.expectEqual(Bundle.Trust.unset, Bundle.empty.trust);
}
