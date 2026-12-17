const std = @import("std");
const testing = std.testing;
const Bundle = std.crypto.Certificate.Bundle;
const flight = @import("trust_flight.zig");

const Certificate = std.crypto.Certificate;

const r1_pem = @embedFile("trust-certs/r1.pem");
const r2_pem = @embedFile("trust-certs/r2.pem");
const i1_pem = @embedFile("trust-certs/i1.pem");
const leaf_r1_pem = @embedFile("trust-certs/leaf-r1.pem");
const leaf_r2_pem = @embedFile("trust-certs/leaf-r2.pem");
const leaf_i1_pem = @embedFile("trust-certs/leaf-i1.pem");
const shadow_a_pem = @embedFile("trust-extra/shadow-a.pem");
const shadow_b_pem = @embedFile("trust-extra/shadow-b.pem");
const leaf_shadow_a_pem = @embedFile("trust-extra/leaf-shadow-a.pem");
const leaf_shadow_b_pem = @embedFile("trust-extra/leaf-shadow-b.pem");
const expired_root_pem = @embedFile("trust-extra/expired-root.pem");
const leaf_expired_root_pem = @embedFile("trust-extra/leaf-expired-root.pem");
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

// The compiled store: each test writes one with flight.writeStore and loads it by path, with stderr
// captured so that the one line a broken load writes is asserted rather than printed.

fn now() std.Io.Timestamp {
    return std.Io.Clock.real.now(testing.io);
}

const store_path_len = ".zig-cache/tmp/".len + @typeInfo(@FieldType(std.testing.TmpDir, "sub_path")).array.len + "/store".len;

const Load = struct {
    result: Bundle.LoadTrustError!void,
    /// What the load wrote to stderr; free with testing.allocator.
    stderr: []u8,
    /// The path the store was loaded by.
    path: [store_path_len]u8,
};

/// Writes `files` as a store in a fresh tmp dir, runs `edit` on it when given, and loads it into `cb`
/// with `gpa`, by its relative path, with fd 2 redirected to a file.
fn loadStoreWith(
    cb: *Bundle,
    gpa: std.mem.Allocator,
    files: flight.StoreFiles,
    edit: ?*const fn (std.Io.Dir) anyerror!void,
) !Load {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "store", .default_dir);
    var store = try tmp.dir.openDir(io, "store", .{});
    defer store.close(io);
    try flight.writeStore(store, io, files);
    if (edit) |f| try f(store);
    var path: [store_path_len]u8 = undefined;
    _ = try std.fmt.bufPrint(&path, ".zig-cache/tmp/{s}/store", .{&tmp.sub_path});

    var capture = try StderrCapture.start(tmp.dir);
    const result = Bundle.loadCompiledTrust(cb, gpa, io, now(), &path);
    const written = try capture.stop(tmp.dir);
    return .{ .result = result, .stderr = written, .path = path };
}

/// fd 2 redirected to `stderr` in a directory, so that what std writes there is asserted, not printed.
const StderrCapture = struct {
    file: std.Io.File,
    saved: std.Io.File,

    fn start(dir: std.Io.Dir) !StderrCapture {
        const file = try dir.createFile(testing.io, "stderr", .{ .read = true });
        errdefer file.close(testing.io);
        const saved = try sys(std.posix.system.dup(std.posix.STDERR_FILENO));
        const capture: StderrCapture = .{ .file = file, .saved = .{ .handle = @intCast(saved), .flags = .{ .nonblocking = false } } };
        errdefer capture.saved.close(testing.io);
        _ = try sys(std.posix.system.dup2(file.handle, std.posix.STDERR_FILENO));
        return capture;
    }

    /// Puts fd 2 back and returns what was written; free with testing.allocator.
    fn stop(capture: *StderrCapture, dir: std.Io.Dir) ![]u8 {
        defer capture.file.close(testing.io);
        defer capture.saved.close(testing.io);
        _ = try sys(std.posix.system.dup2(capture.saved.handle, std.posix.STDERR_FILENO));
        return dir.readFileAlloc(testing.io, "stderr", testing.allocator, .unlimited);
    }
};

fn sys(rc: anytype) !@TypeOf(rc) {
    if (std.posix.errno(rc) != .SUCCESS) return error.Unexpected;
    return rc;
}

/// Loads `files` into `cb`; a load that succeeds must write nothing to stderr.
fn loadStore(cb: *Bundle, files: flight.StoreFiles) !void {
    const load = try loadStoreWith(cb, testing.allocator, files, null);
    defer testing.allocator.free(load.stderr);
    try load.result;
    try testing.expectEqualStrings("", load.stderr);
}

fn expectLoads(files: flight.StoreFiles) !void {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, files);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
}

/// The load into `cb` is broken: nothing is left in it, and stderr got exactly
/// `zig: <store>/<file>: <reason>; trusting nothing`.
fn expectBrokenInto(
    cb: *Bundle,
    files: flight.StoreFiles,
    edit: ?*const fn (std.Io.Dir) anyerror!void,
    file: []const u8,
    reason: []const u8,
) !void {
    const load = try loadStoreWith(cb, testing.allocator, files, edit);
    defer testing.allocator.free(load.stderr);
    try testing.expectError(error.TrustStoreBroken, load.result);
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
    try testing.expectEqual(@as(usize, 0), cb.bytes.items.len);
    try testing.expectEqual(@as(u32, 0), cb.deny_sha256.count());
    try testing.expectEqual(@as(u32, 0), cb.deny_sha1.count());
    try testing.expectEqual(@as(u32, 0), cb.deny_tbs_sha256.count());
    try testing.expectEqual(@as(usize, 0), cb.denied_anchors.items.len);
    const line = try std.fmt.allocPrint(testing.allocator, "zig: {s}/{s}: {s}; trusting nothing\n", .{ &load.path, file, reason });
    defer testing.allocator.free(line);
    try testing.expectEqualStrings(line, load.stderr);
}

fn expectBroken(files: flight.StoreFiles, file: []const u8, reason: []const u8) !void {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try expectBrokenInto(&cb, files, null, file, reason);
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
    for ([_][]const u8{ "mavergreen-trust 1\r\n", "mavergreen-trust 10\n", "mavergreen-trust 4\n", "" }) |f|
        try expectBroken(.{ .format = f }, "format", "unknown format");
    try expectBroken(.{ .format = null }, "format", "missing");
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
    for (lines) |line| try expectBroken(.{ .deny = line }, "deny", "malformed line 1");
    try expectBroken(.{ .deny = "# ok\n\n \n" }, "deny", "malformed line 3");
    try expectBroken(.{ .deny = null }, "deny", "missing");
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
    try expectBroken(.{ .keychain = null, .bundle = r1_pem }, "keychain-anchors.pem", "missing");
}

test "missing_bundle_anchors_broken" {
    try expectBroken(.{ .keychain = r1_pem, .bundle = null }, "bundle-anchors.pem", "missing");
}

test "anchor_file_is_directory_broken" {
    const mkdir = struct {
        fn f(store: std.Io.Dir) anyerror!void {
            try store.createDir(testing.io, "bundle-anchors.pem", .default_dir);
        }
    }.f;
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try expectBrokenInto(&cb, .{ .bundle = null }, mkdir, "bundle-anchors.pem", "unreadable (IsDir)");
}

test "garbled_der_broken" {
    try expectBroken(
        .{ .keychain = r1_pem ++ "-----BEGIN CERTIFICATE-----\nbm90IGEgY2VydGlmaWNhdGUK\n-----END CERTIFICATE-----\n" },
        "keychain-anchors.pem",
        "certificate block 2 is not a certificate",
    );
}

test "truncated_der_broken" {
    const d = try derOf(r1_pem);
    defer testing.allocator.free(d);
    const pem = try pemOf(d[0 .. d.len - 10]);
    defer testing.allocator.free(pem);
    try expectBroken(.{ .keychain = pem }, "keychain-anchors.pem", "certificate block 1 is not a certificate");
}

test "missing_end_marker_broken" {
    try expectBroken(.{ .keychain = r1_pem[0..std.mem.find(u8, r1_pem, "-----END").?] }, "keychain-anchors.pem", "certificate block 1 is not valid PEM");
}

test "bad_base64_broken" {
    try expectBroken(
        .{ .bundle = "-----BEGIN CERTIFICATE-----\nMIIB4T*CCAYeg\n-----END CERTIFICATE-----\n" },
        "bundle-anchors.pem",
        "certificate block 1 is not valid PEM",
    );
}

test "trailing_bytes_after_cert_broken" {
    const d = try derOf(r1_pem);
    defer testing.allocator.free(d);
    const extended = try std.mem.concat(testing.allocator, u8, &.{ d, &.{ 0x05, 0x00 } });
    defer testing.allocator.free(extended);
    const pem = try pemOf(extended);
    defer testing.allocator.free(pem);
    try expectBroken(.{ .keychain = pem }, "keychain-anchors.pem", "certificate block 1 is not a certificate");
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
    // The tbsCertificate's signature field, which must stay equal to the outer signatureAlgorithm.
    const version = try der.Element.parse(d, tbs.slice.start);
    const serial = try der.Element.parse(d, version.slice.end);
    const inner_algo = try der.Element.parse(d, serial.slice.end);
    const inner_oid = try der.Element.parse(d, inner_algo.slice.start);
    try testing.expectEqualSlices(u8, d[oid.slice.start..oid.slice.end], d[inner_oid.slice.start..inner_oid.slice.end]);
    // ecdsa-with-SHA256 becomes 1.2.840.10045.4.3.127, which Zig does not know
    d[oid.slice.end - 1] = 0x7f;
    d[inner_oid.slice.end - 1] = 0x7f;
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
    const deny = try sha256Line(r2_pem);
    try expectBrokenInto(&cb, .{ .format = "mavergreen-trust 4\n", .keychain = r1_pem, .deny = &deny }, null, "format", "unknown format");
    try testing.expectError(error.TrustStoreBroken, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "broken_after_deny_leaves_no_deny" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try expectBrokenInto(&cb, .{ .keychain = r1_pem ++ r2_pem, .bundle = null, .deny = &deny }, null, "bundle-anchors.pem", "missing");
}

test "reload_clears_previous" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = r1_pem });
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try expectBrokenInto(&cb, .{ .keychain = r1_pem, .deny = null }, null, "deny", "missing");
    try loadStore(&cb, .{ .keychain = r2_pem });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
}

test "sha1_denied_anchor_dropped_at_load" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny_text = "sha1 " ++ try hexDigest(std.crypto.hash.Sha1, r1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem ++ r2_pem, .deny = deny_text[0..] });
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try testing.expectEqual(@as(usize, 1), cb.denied_anchors.items.len);
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(?u32, null), cb.find(try subjectOf(r1_pem, &buf)));
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "expired_denied_anchor_still_denied" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(expired_root_pem);
    try loadStore(&cb, .{ .keychain = expired_root_pem ++ r1_pem, .deny = &deny });
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_expired_root_pem));
}

test "offmac_rescan_clears_compiled_fields" {
    if (@import("builtin").os.tag.isDarwin()) return error.SkipZigTest;
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny_text = try sha256Line(r1_pem) ++ "\nsha1 " ++ try hexDigest(std.crypto.hash.Sha1, r2_pem);
    try loadStore(&cb, .{ .keychain = r1_pem ++ r2_pem ++ i1_pem, .deny = deny_text[0..] });
    try testing.expectEqual(@as(usize, 2), cb.denied_anchors.items.len);
    try cb.rescan(testing.allocator, testing.io, now());
    try testing.expectEqual(Bundle.Trust.unset, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.deny_sha256.count());
    try testing.expectEqual(@as(u32, 0), cb.deny_sha1.count());
    try testing.expectEqual(@as(usize, 0), cb.denied_anchors.items.len);
    try testing.expectError(error.CertificateIssuerNotFound, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "out_of_memory_is_broken_with_one_line" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const load = try loadStoreWith(&cb, failing.allocator(), .{ .keychain = r1_pem }, null);
    defer testing.allocator.free(load.stderr);
    try testing.expectError(error.OutOfMemory, load.result);
    try testing.expectEqual(Bundle.Trust.broken, cb.trust);
    const line = try std.fmt.allocPrint(testing.allocator, "zig: {s}/format: out of memory; trusting nothing\n", .{&load.path});
    defer testing.allocator.free(line);
    try testing.expectEqualStrings(line, load.stderr);
}

test "empty_is_unset" {
    try testing.expectEqual(Bundle.Trust.unset, Bundle.empty.trust);
}

// Choosing the build: `uid/<uid>/current` over `system/current` under a trust root, each a symlink to
// a store, as ca-certs installs them. Absent and broken are told apart by lstat, as openssl does.

const test_uid: u32 = 4242;

const SystemLoad = struct {
    result: Bundle.LoadTrustError!Bundle.SystemTrust,
    /// What the load wrote to stderr; free with testing.allocator.
    stderr: []u8,
};

/// A tmp dir holding the trust root at `root` (when `make`), so that `<path>` names root-relative paths.
const Layout = struct {
    tmp: testing.TmpDir,
    path_buf: [store_path_len + 64]u8 = undefined,

    fn init() !Layout {
        var layout: Layout = .{ .tmp = testing.tmpDir(.{}) };
        try layout.tmp.dir.createDir(testing.io, "parent", .default_dir);
        return layout;
    }

    fn deinit(layout: *Layout) void {
        layout.tmp.cleanup();
    }

    /// The cwd-relative path of `sub` in the tmp dir.
    fn path(layout: *Layout, sub: []const u8) ![]const u8 {
        return std.fmt.bufPrint(&layout.path_buf, ".zig-cache/tmp/{s}/{s}", .{ &layout.tmp.sub_path, sub });
    }

    /// `link` (e.g. "parent/trust/system/current") as a symlink to a store holding `files` beside it,
    /// or to nothing when `files` is null.
    fn build(layout: *Layout, link: []const u8, files: ?flight.StoreFiles) !void {
        const io = testing.io;
        const parent = std.fs.path.dirname(link).?;
        try layout.tmp.dir.createDirPath(io, parent);
        if (files) |f| {
            var d = try layout.tmp.dir.createDirPathOpen(io, try std.fmt.bufPrint(&layout.path_buf, "{s}/store", .{parent}), .{});
            defer d.close(io);
            try flight.writeStore(d, io, f);
        }
        try layout.tmp.dir.symLink(io, if (files != null) "store" else "nowhere", link, .{});
    }

    fn chmod(layout: *Layout, sub: []const u8, mode: std.posix.mode_t) !void {
        try layout.tmp.dir.setFilePermissions(testing.io, sub, @fromBackingInt(@intCast(mode)), .{});
    }

    /// `loadSystemTrust` of the root at `root` into `cb`, with fd 2 captured.
    fn load(layout: *Layout, cb: *Bundle, root: []const u8) !SystemLoad {
        var capture = try StderrCapture.start(layout.tmp.dir);
        const result = Bundle.loadSystemTrust(cb, testing.allocator, testing.io, now(), try layout.path(root), test_uid);
        return .{ .result = result, .stderr = try capture.stop(layout.tmp.dir) };
    }

    /// The load of `root` is broken, and stderr got exactly `zig: <tmp>/<failed>: <reason>; trusting nothing`.
    fn expectBroken(layout: *Layout, root: []const u8, failed: []const u8, reason: []const u8) !void {
        var cb: Bundle = .empty;
        defer cb.deinit(testing.allocator);
        const got = try layout.load(&cb, root);
        defer testing.allocator.free(got.stderr);
        try testing.expectError(error.TrustStoreBroken, got.result);
        try testing.expectEqual(Bundle.Trust.broken, cb.trust);
        try testing.expectEqual(@as(u32, 0), cb.map.count());
        const line = try std.fmt.allocPrint(testing.allocator, "zig: {s}: {s}; trusting nothing\n", .{ try layout.path(failed), reason });
        defer testing.allocator.free(line);
        try testing.expectEqualStrings(line, got.stderr);
    }

    /// The load of `root` is absent: `cb` empty and `.unset`, and nothing written.
    fn expectAbsent(layout: *Layout, root: []const u8) !void {
        var cb: Bundle = .empty;
        defer cb.deinit(testing.allocator);
        try loadStore(&cb, .{ .keychain = r1_pem });
        const got = try layout.load(&cb, root);
        defer testing.allocator.free(got.stderr);
        try testing.expectEqual(Bundle.SystemTrust.absent, try got.result);
        try testing.expectEqual(Bundle.Trust.unset, cb.trust);
        try testing.expectEqual(@as(u32, 0), cb.map.count());
        try testing.expectEqual(@as(usize, 0), cb.bytes.items.len);
        try testing.expectEqualStrings("", got.stderr);
    }
};

/// As root, mode 000 stops nothing: the unreadable cases cannot be made.
fn skipIfRoot() !void {
    const builtin = @import("builtin");
    const euid = if (builtin.os.tag == .linux) std.os.linux.geteuid() else if (builtin.os.tag.isDarwin()) std.c.geteuid() else return error.SkipZigTest;
    if (euid == 0) return error.SkipZigTest;
}

test "system_when_no_uid_dir" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const got = try layout.load(&cb, "parent/trust");
    defer testing.allocator.free(got.stderr);
    try testing.expectEqual(Bundle.SystemTrust.present, try got.result);
    try testing.expectEqualStrings("", got.stderr);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try verifyAnchorOf(&cb, leaf_r1_pem);
}

test "uid_over_system" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    try layout.build(std.fmt.comptimePrint("parent/trust/uid/{d}/current", .{test_uid}), .{});
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const got = try layout.load(&cb, "parent/trust");
    defer testing.allocator.free(got.stderr);
    try testing.expectEqual(Bundle.SystemTrust.present, try got.result);
    try testing.expectEqualStrings("", got.stderr);
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 0), cb.map.count());
}

test "uid_dangling_current_is_broken" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    const uid_current = std.fmt.comptimePrint("parent/trust/uid/{d}/current", .{test_uid});
    try layout.build(uid_current, null);
    try layout.expectBroken("parent/trust", uid_current ++ "/format", "missing");
}

test "absent_root" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.expectAbsent("parent/trust");
}

test "root_parent_is_file_absent" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.tmp.dir.writeFile(testing.io, .{ .sub_path = "file", .data = "" });
    try layout.expectAbsent("file/trust");
}

test "root_is_file_broken" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.tmp.dir.writeFile(testing.io, .{ .sub_path = "parent/trust", .data = "" });
    try layout.expectBroken("parent/trust", "parent/trust/system/current/format", "unreadable (NotDir)");
}

test "system_current_missing_broken" {
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.tmp.dir.createDirPath(testing.io, "parent/trust/uid");
    try layout.expectBroken("parent/trust", "parent/trust/system/current/format", "missing");
}

test "root_unreadable_is_broken" {
    try skipIfRoot();
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    try layout.chmod("parent/trust", 0o000);
    defer layout.chmod("parent/trust", 0o755) catch {};
    try layout.expectBroken("parent/trust", std.fmt.comptimePrint("parent/trust/uid/{d}/current", .{test_uid}), "unreadable (AccessDenied)");
}

test "root_parent_unreadable_is_broken" {
    try skipIfRoot();
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    try layout.chmod("parent", 0o000);
    defer layout.chmod("parent", 0o755) catch {};
    try layout.expectBroken("parent/trust", "parent/trust", "unreadable (AccessDenied)");
}

test "uid_dir_unreadable_is_broken" {
    try skipIfRoot();
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    const uid_dir = std.fmt.comptimePrint("parent/trust/uid/{d}", .{test_uid});
    try layout.build(uid_dir ++ "/current", .{ .keychain = r1_pem });
    try layout.chmod(uid_dir, 0o000);
    defer layout.chmod(uid_dir, 0o755) catch {};
    try layout.expectBroken("parent/trust", uid_dir ++ "/current", "unreadable (AccessDenied)");
}

test "build_dir_unreadable_is_broken" {
    try skipIfRoot();
    var layout: Layout = try .init();
    defer layout.deinit();
    try layout.build("parent/trust/system/current", .{ .keychain = r1_pem });
    try layout.chmod("parent/trust/system/store", 0o000);
    defer layout.chmod("parent/trust/system/store", 0o755) catch {};
    try layout.expectBroken("parent/trust", "parent/trust/system/current/format", "unreadable (AccessDenied)");
}

// The veto in tls.Client: every certificate on the chain the client builds is checked against the
// deny list before it is parsed, the anchor reached is checked too, and a broken store refuses. "Compiled" means a
// bundle from loadCompiledTrust.

/// The handshake's verdict on the chain of certificates in `chain_pem`.
fn verdictOf(chain_pem: []const u8, host_name: ?[]const u8, ca: flight.CaMode, trust_store: ?*const Bundle) !flight.Verdict {
    const gpa = testing.allocator;
    const chain = try flight.derChainFromPem(gpa, chain_pem);
    defer flight.freeChain(gpa, chain);
    return flight.verifyChain(gpa, testing.io, chain, host_name, ca, trust_store);
}

fn sha1Line(pem: []const u8) ![5 + 40]u8 {
    return ("sha1 ".* ++ try hexDigest(std.crypto.hash.Sha1, pem));
}

/// A broken store in `cb`, its one line asserted.
fn loadBroken(cb: *Bundle) !void {
    try expectBrokenInto(cb, .{ .format = "mavergreen-trust 4\n", .keychain = r1_pem }, null, "format", "unknown format");
}

test "denied_leaf_sha256" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(leaf_r1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, host, .{ .bundle = &cb }, null));
}

test "denied_intermediate_sha1" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha1Line(i1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_i1_pem ++ i1_pem, host, .{ .bundle = &cb }, null));
}

// The veto covers the chain the client builds and the anchor it reaches (CONSUMER.md rule 5). A
// certificate the server sends after the one an anchor verifies is an extra: it passes no trust,
// and a denied or malformed one is ignored, as upstream ignores it.

test "denied_extra_after_anchor_point_accepted" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(i1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem ++ i1_pem, host, .{ .bundle = &cb }, null));
}

test "denied_extra_cert_outside_path_accepted" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(leaf_r2_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem ++ leaf_r2_pem, host, .{ .bundle = &cb }, null));
}

test "malformed_extra_accepted" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = r1_pem });
    const leaf = try derOf(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    const extra = try withTrailingByte(leaf_r2_pem);
    defer testing.allocator.free(extra);
    try testing.expectEqual(flight.Verdict.accept, try verdictOfDer(&.{ leaf, extra }, .{ .bundle = &cb }));
}

test "denied_intermediate_in_chain_denied" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(i1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_i1_pem ++ i1_pem ++ leaf_r2_pem, host, .{ .bundle = &cb }, null));
}

test "expired_leaf_under_caller_denied_anchor_denied" {
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try loadStore(&store, .{ .deny = &deny });
    const leaf = try derOf(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    const after_expiry: std.Io.Timestamp = .{ .nanoseconds = @as(i96, 4102444800 + 86400) * std.time.ns_per_s }; // 2100-01-02
    const chains: []const []const []const u8 = &.{&.{leaf}};
    try testing.expectEqual(flight.Verdict.denied, try flight.verifyChainsAt(testing.allocator, testing.io, chains, host, .{ .bundle = &caller }, &store, after_expiry));
}

test "denied_beats_untrusted" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(leaf_r2_pem);
    try loadStore(&cb, .{ .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r2_pem, host, .{ .bundle = &cb }, null));
}

test "denied_beats_host_mismatch" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(i1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_i1_pem ++ i1_pem, "other.test", .{ .bundle = &cb }, null));
}

test "broken_store_refuses_bundle" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadBroken(&cb);
    try testing.expectEqual(flight.Verdict.store_broken, try verdictOf(leaf_r1_pem, host, .{ .bundle = &cb }, null));
}

test "caller_bundle_anchor_vetoed" {
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try loadStore(&store, .{ .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, host, .{ .bundle = &caller }, &store));
}

test "caller_bundle_refused_by_broken_store" {
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    try loadBroken(&store);
    try testing.expectEqual(flight.Verdict.store_broken, try verdictOf(leaf_r1_pem, host, .{ .bundle = &caller }, &store));
}

test "self_signed_pin_denied" {
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    const deny = try sha256Line(leaf_r1_pem);
    try loadStore(&store, .{ .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, host, .self_signed, &store));
}

test "self_signed_accepts_undenied" {
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    try loadStore(&store, .{});
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(r1_pem, null, .self_signed, &store));
}

test "self_signed_refused_by_broken_store" {
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    try loadBroken(&store);
    try testing.expectEqual(flight.Verdict.store_broken, try verdictOf(r1_pem, null, .self_signed, &store));
}

test "no_verification_unchanged" {
    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    const deny = try sha256Line(leaf_r1_pem);
    try loadStore(&store, .{ .deny = &deny });
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem, host, .no_verification, &store));
}

test "offmac_caller_bundle_upstream" {
    if (@import("builtin").os.tag.isDarwin()) return error.SkipZigTest;
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem, host, .{ .bundle = &caller }, null));
}

// A certificate re-encoded without changing what is signed (a trailing byte, a non-minimal length,
// parameters added to the outer signatureAlgorithm) hashes differently from the one denied. With a
// compiled store, every certificate on the chain must be strictly encoded, or the chain is refused.

/// The handshake's verdict on `chain`, a list of DER certificates.
fn verdictOfDer(chain: []const []const u8, ca: flight.CaMode) !flight.Verdict {
    return flight.verifyChain(testing.allocator, testing.io, chain, host, ca, null);
}

fn derHeader(buf: *[4]u8, tag: u8, len: usize) []const u8 {
    buf[0] = tag;
    if (len < 0x80) {
        buf[1] = @intCast(len);
        return buf[0..2];
    }
    if (len < 0x100) {
        buf[1] = 0x81;
        buf[2] = @intCast(len);
        return buf[0..3];
    }
    buf[1] = 0x82;
    std.mem.writeInt(u16, buf[2..4], @intCast(len), .big);
    return buf[0..4];
}

/// `pem`'s certificate with `0x00` appended. Free with testing.allocator.
fn withTrailingByte(pem: []const u8) ![]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    return std.mem.concat(testing.allocator, u8, &.{ d, &.{0x00} });
}

/// `pem`'s certificate with its outer length in four bytes, not two. Free with testing.allocator.
fn withLongFormLength(pem: []const u8) ![]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    try testing.expectEqualSlices(u8, &.{ 0x30, 0x82 }, d[0..2]);
    return std.mem.concat(testing.allocator, u8, &.{ &.{ 0x30, 0x84, 0x00, 0x00 }, d[2..] });
}

/// `pem`'s certificate with NULL parameters added to its outer signatureAlgorithm, which no longer
/// equals the tbsCertificate's signature field. Free with testing.allocator.
fn withOuterSigalgParams(pem: []const u8) ![]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    const der = Certificate.der;
    const cert = try der.Element.parse(d, 0);
    const tbs = try der.Element.parse(d, cert.slice.start);
    const alg = try der.Element.parse(d, tbs.slice.end);
    var alg_header: [4]u8 = undefined;
    var cert_header: [4]u8 = undefined;
    const new_alg = try std.mem.concat(testing.allocator, u8, &.{
        derHeader(&alg_header, 0x30, alg.slice.end - alg.slice.start + 2), d[alg.slice.start..alg.slice.end], &.{ 0x05, 0x00 },
    });
    defer testing.allocator.free(new_alg);
    const contents_len = (tbs.slice.end - cert.slice.start) + new_alg.len + (cert.slice.end - alg.slice.end);
    return std.mem.concat(testing.allocator, u8, &.{
        derHeader(&cert_header, 0x30, contents_len), d[cert.slice.start..tbs.slice.end], new_alg, d[alg.slice.end..cert.slice.end],
    });
}

fn compiledR1Denying(cb: *Bundle, denied_pem: ?[]const u8) !void {
    if (denied_pem) |p| {
        const deny = try sha256Line(p);
        try loadStore(cb, .{ .keychain = r1_pem, .deny = &deny });
    } else try loadStore(cb, .{ .keychain = r1_pem });
}

/// A certificate that is not strict DER is refused as untrusted, not accepted, and not reported
/// denied: its digest is not the one on the deny list.
fn expectRefusedAsMalformed(verdict: flight.Verdict) !void {
    try testing.expectEqualDeep(flight.Verdict{ .untrusted = error.TlsCertificateNotVerified }, verdict);
}

test "denied_leaf_trailing_byte" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, leaf_r1_pem);
    const leaf = try withTrailingByte(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    try expectRefusedAsMalformed(try verdictOfDer(&.{leaf}, .{ .bundle = &cb }));
}

test "denied_intermediate_long_form_length" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, i1_pem);
    const leaf = try derOf(leaf_i1_pem);
    defer testing.allocator.free(leaf);
    const intermediate = try withLongFormLength(i1_pem);
    defer testing.allocator.free(intermediate);
    try expectRefusedAsMalformed(try verdictOfDer(&.{ leaf, intermediate }, .{ .bundle = &cb }));
}

test "denied_leaf_outer_sigalg_mismatch" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, leaf_r1_pem);
    const leaf = try withOuterSigalgParams(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    try expectRefusedAsMalformed(try verdictOfDer(&.{leaf}, .{ .bundle = &cb }));
}

test "undenied_leaf_trailing_byte_refused" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, null);
    const leaf = try withTrailingByte(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    try expectRefusedAsMalformed(try verdictOfDer(&.{leaf}, .{ .bundle = &cb }));
}

test "upstream_store_trailing_byte_upstream_verdict" {
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    const leaf = try withTrailingByte(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    var upstream: Bundle = .empty;
    upstream.trust = .upstream;
    const chain: []const []const u8 = &.{leaf};
    try testing.expectEqual(flight.Verdict.accept, try flight.verifyChain(testing.allocator, testing.io, chain, host, .{ .bundle = &caller }, &upstream));
    var compiled: Bundle = .empty;
    defer compiled.deinit(testing.allocator);
    try loadStore(&compiled, .{});
    try expectRefusedAsMalformed(try flight.verifyChain(testing.allocator, testing.io, chain, host, .{ .bundle = &caller }, &compiled));
}

test "strict_control_accepts" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, null);
    const leaf = try derOf(leaf_i1_pem);
    defer testing.allocator.free(leaf);
    const intermediate = try derOf(i1_pem);
    defer testing.allocator.free(intermediate);
    try testing.expectEqual(flight.Verdict.accept, try verdictOfDer(&.{ leaf, intermediate }, .{ .bundle = &cb }));
}

// In the store, an anchor whose outer layer is well-formed but not strict DER (BER lengths, as a
// user-added keychain root may have, or an outer signatureAlgorithm unequal to the tbs one) is
// skipped like an unusable certificate, not broken; denied, it still makes a chain reaching it denied.

/// `der_bytes` as one PEM block followed by r2. Free with testing.allocator.
fn beforeR2(der_bytes: []const u8) ![]u8 {
    const pem = try pemOf(der_bytes);
    defer testing.allocator.free(pem);
    return std.mem.concat(testing.allocator, u8, &.{ pem, r2_pem });
}

fn expectSkippedAnchor(der_bytes: []const u8) !void {
    const keychain = try beforeR2(der_bytes);
    defer testing.allocator.free(keychain);
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = keychain });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(?u32, null), cb.find(try subjectOf(r1_pem, &buf)));
    try testing.expectEqualDeep(flight.Verdict{ .untrusted = error.TlsCertificateNotVerified }, try verifyLeafR1(&cb, host));
}

test "long_form_length_anchor_skipped" {
    const d = try withLongFormLength(r1_pem);
    defer testing.allocator.free(d);
    try expectSkippedAnchor(d);
}

test "outer_sigalg_mismatch_anchor_skipped" {
    const d = try withOuterSigalgParams(r1_pem);
    defer testing.allocator.free(d);
    try expectSkippedAnchor(d);
}

test "long_form_length_denied_anchor_denied" {
    const d = try withLongFormLength(r1_pem);
    defer testing.allocator.free(d);
    const keychain = try beforeR2(d);
    defer testing.allocator.free(keychain);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(d, &digest, .{});
    const deny = "sha256 ".* ++ std.fmt.bytesToHex(digest, .lower);
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try loadStore(&cb, .{ .keychain = keychain, .deny = &deny });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(usize, 1), cb.denied_anchors.items.len);
    try testing.expectEqual(flight.Verdict.denied, try verifyLeafR1(&cb, host));
}

test "denied_in_second_certificate_message_ignored" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    try compiledR1Denying(&cb, leaf_r2_pem);
    const first = try derOf(leaf_r1_pem);
    defer testing.allocator.free(first);
    const second = try derOf(leaf_r2_pem);
    defer testing.allocator.free(second);
    const chains: []const []const []const u8 = &.{ &.{first}, &.{second} };
    try testing.expectEqual(flight.Verdict.accept, try flight.verifyChains(testing.allocator, testing.io, chains, host, .{ .bundle = &cb }, null));
}

// Format 2: `tbs-sha256` deny lines, the SHA-256 of the tbsCertificate TLV, which is all the issuer
// signs, so no re-encoding of the certificate around it (an ECDSA s flipped to n - s, say) escapes.

/// The tbsCertificate TLV of `d`.
fn tbsOf(d: []const u8) ![]const u8 {
    const der = Certificate.der;
    const cert = try der.Element.parse(d, 0);
    const tbs = try der.Element.parse(d, cert.slice.start);
    return d[cert.slice.start..tbs.slice.end];
}

fn tbsLine(pem: []const u8) ![11 + 64]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(try tbsOf(d), &digest, .{});
    return "tbs-sha256 ".* ++ std.fmt.bytesToHex(digest, .lower);
}

fn sha256Of(d: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(d, &digest, .{});
    return digest;
}

/// A minimal DER INTEGER holding the unsigned big-endian `magnitude`.
fn derInteger(buf: *[40]u8, magnitude: []const u8) []const u8 {
    var m = magnitude;
    while (m.len > 1 and m[0] == 0) m = m[1..];
    const pad: usize = if (m[0] & 0x80 != 0) 1 else 0;
    buf[0] = 0x02;
    buf[1] = @intCast(m.len + pad);
    buf[2] = 0;
    @memcpy(buf[2 + pad ..][0..m.len], m);
    return buf[0 .. 2 + pad + m.len];
}

/// `pem`'s P-256 ECDSA certificate with its signature's s replaced by n - s: as valid, re-encoded
/// minimally, and a different whole-certificate digest. Free with testing.allocator.
fn withFlippedS(pem: []const u8) ![]u8 {
    const d = try derOf(pem);
    defer testing.allocator.free(d);
    const der = Certificate.der;
    const cert = try der.Element.parse(d, 0);
    const tbs = try der.Element.parse(d, cert.slice.start);
    const alg = try der.Element.parse(d, tbs.slice.end);
    const bits = try der.Element.parse(d, alg.slice.end);
    try testing.expectEqual(@as(u8, 0), d[bits.slice.start]); // no unused bits
    const sig = try der.Element.parse(d, bits.slice.start + 1);
    const r = try der.Element.parse(d, sig.slice.start);
    const s_elem = try der.Element.parse(d, r.slice.end);
    try testing.expect(s_elem.slice.end - s_elem.slice.start <= 33);
    var s_bytes: [33]u8 = @splat(0);
    const s_len = s_elem.slice.end - s_elem.slice.start;
    @memcpy(s_bytes[33 - s_len ..], d[s_elem.slice.start..s_elem.slice.end]);
    const s_value = std.mem.readInt(u264, &s_bytes, .big);
    const n: u264 = std.crypto.ecc.P256.scalar.field_order;
    var flipped: [33]u8 = undefined;
    std.mem.writeInt(u264, &flipped, n - s_value, .big);

    var s_buf: [40]u8 = undefined;
    const new_s = derInteger(&s_buf, &flipped);
    const r_tlv = d[sig.slice.start..r.slice.end];
    var h1: [4]u8 = undefined;
    var h2: [4]u8 = undefined;
    var h3: [4]u8 = undefined;
    const sig_header = derHeader(&h1, 0x30, r_tlv.len + new_s.len);
    const bits_header = derHeader(&h2, 0x03, 1 + sig_header.len + r_tlv.len + new_s.len);
    const outer_len = (alg.slice.end - cert.slice.start) + bits_header.len + 1 + sig_header.len + r_tlv.len + new_s.len;
    return std.mem.concat(testing.allocator, u8, &.{
        derHeader(&h3, 0x30, outer_len), d[cert.slice.start..alg.slice.end], bits_header, &.{0x00}, sig_header, r_tlv, new_s,
    });
}

test "format_2_accepted" {
    for ([_][]const u8{ "mavergreen-trust 2", "mavergreen-trust 2\n", "mavergreen-trust 2\nmore\n" }) |f|
        try expectLoads(.{ .format = f });
}

test "format_4_broken" {
    for ([_][]const u8{ "mavergreen-trust 4\n", "mavergreen-trust 2\r\n", "mavergreen-trust 20\n" }) |f|
        try expectBroken(.{ .format = f }, "format", "unknown format");
}

test "tbs_line_in_format_1_broken" {
    const line = try tbsLine(leaf_r1_pem);
    const deny = "# c\n" ++ line ++ "\n";
    try expectBroken(.{ .deny = deny }, "deny", "malformed line 2");
}

test "tbs_lines_malformed_in_format_2" {
    const line = try tbsLine(leaf_r1_pem);
    var upper = line;
    for (upper[11..]) |*c| c.* = std.ascii.toUpper(c.*);
    for ([_][]const u8{ line[0..74] ++ "\n", upper ++ "\n", line ++ " \n", "tbs-sha1 " ++ line[11..51] ++ "\n" }) |deny|
        try expectBroken(.{ .format = "mavergreen-trust 2\n", .deny = deny }, "deny", "malformed line 1");
}

test "tbs_deny_refuses_reencoded_leaf" {
    const flipped = try withFlippedS(leaf_r1_pem);
    defer testing.allocator.free(flipped);
    const original = try derOf(leaf_r1_pem);
    defer testing.allocator.free(original);
    try testing.expect(!std.mem.eql(u8, &sha256Of(original), &sha256Of(flipped)));
    try testing.expectEqualSlices(u8, try tbsOf(original), try tbsOf(flipped));
    try testing.expect(Bundle.isStrictCertificate(flipped));

    // A whole-certificate line does not catch the flipped leaf, which still verifies.
    var by_cert: Bundle = .empty;
    defer by_cert.deinit(testing.allocator);
    const cert_line = try sha256Line(leaf_r1_pem);
    try loadStore(&by_cert, .{ .keychain = r1_pem, .deny = &cert_line });
    try testing.expectEqual(flight.Verdict.denied, try verdictOfDer(&.{original}, .{ .bundle = &by_cert }));
    try testing.expectEqual(flight.Verdict.accept, try verdictOfDer(&.{flipped}, .{ .bundle = &by_cert }));

    // A tbs line catches both.
    var by_tbs: Bundle = .empty;
    defer by_tbs.deinit(testing.allocator);
    const line = try tbsLine(leaf_r1_pem);
    try loadStore(&by_tbs, .{ .format = "mavergreen-trust 2\n", .keychain = r1_pem, .deny = &line });
    try testing.expectEqual(flight.Verdict.denied, try verdictOfDer(&.{original}, .{ .bundle = &by_tbs }));
    try testing.expectEqual(flight.Verdict.denied, try verdictOfDer(&.{flipped}, .{ .bundle = &by_tbs }));
}

test "tbs_deny_filters_anchor_at_load" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const line = try tbsLine(r1_pem);
    try loadStore(&cb, .{ .format = "mavergreen-trust 2\n", .keychain = r1_pem ++ r2_pem, .deny = &line });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 1), cb.map.count());
    try testing.expectEqual(@as(usize, 1), cb.denied_anchors.items.len);
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(?u32, null), cb.find(try subjectOf(r1_pem, &buf)));
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_r1_pem));
}

test "format_1_store_unchanged" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "# c\n\n" ++ try sha256Line(i1_pem) ++ "\nsha1 " ++ try hexDigest(std.crypto.hash.Sha1, leaf_r2_pem);
    try loadStore(&cb, .{ .keychain = r1_pem, .bundle = r2_pem, .deny = deny });
    try testing.expectEqual(Bundle.Trust.compiled, cb.trust);
    try testing.expectEqual(@as(u32, 2), cb.map.count());
    try testing.expectEqual(flight.Verdict.accept, try verifyLeafR1(&cb, host));
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_i1_pem ++ i1_pem, host, .{ .bundle = &cb }, null));
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r2_pem, host, .{ .bundle = &cb }, null));
}

// A caller's anchor is vetoed in the form openssl's X509_digest sees: the outer SEQUENCE, the
// signatureAlgorithm and the signature under minimal length headers, the tbsCertificate verbatim.
// So a denied root re-encoded with a long-form length in a caller's bundle is still denied.

test "caller_bundle_reencoded_anchor_denied" {
    const io = testing.io;
    const d = try withLongFormLength(r1_pem);
    defer testing.allocator.free(d);
    const pem = try pemOf(d);
    defer testing.allocator.free(pem);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "r1-long.pem", .data = pem });
    var caller: Bundle = .empty;
    defer caller.deinit(testing.allocator);
    try caller.addCertsFromFilePath(testing.allocator, io, now(), tmp.dir, "r1-long.pem");
    try testing.expectEqual(@as(u32, 1), caller.map.count());

    var store: Bundle = .empty;
    defer store.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try loadStore(&store, .{ .deny = &deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, host, .{ .bundle = &caller }, &store));

    var store_sha1: Bundle = .empty;
    defer store_sha1.deinit(testing.allocator);
    const deny_sha1 = try sha1Line(r1_pem);
    try loadStore(&store_sha1, .{ .deny = &deny_sha1 });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, host, .{ .bundle = &caller }, &store_sha1));
}

// The denied root a chain reaches, though never sent, makes it denied whatever else is wrong with
// the leaf: an expired leaf under it is denied, not untrusted, as openssl reports it.

test "expired_leaf_under_unsent_denied_root_denied" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = try sha256Line(r1_pem);
    try loadStore(&cb, .{ .keychain = r1_pem ++ r2_pem, .deny = &deny });
    const leaf = try derOf(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    const after_expiry: std.Io.Timestamp = .{ .nanoseconds = @as(i96, 4102444800 + 86400) * std.time.ns_per_s }; // 2100-01-02
    const chains: []const []const []const u8 = &.{&.{leaf}};
    try testing.expectEqual(flight.Verdict.denied, try flight.verifyChainsAt(testing.allocator, testing.io, chains, host, .{ .bundle = &cb }, null, after_expiry));
    // Control: the same leaf under a store holding r1, undenied, is refused as expired.
    var other: Bundle = .empty;
    defer other.deinit(testing.allocator);
    try loadStore(&other, .{ .keychain = r1_pem });
    try testing.expectEqualDeep(flight.Verdict{ .untrusted = error.CertificateExpired }, try flight.verifyChainsAt(testing.allocator, testing.io, chains, host, .{ .bundle = &other }, null, after_expiry));
}

// A tbs line is looked up wherever the tbsCertificate can be found, the first child of the outer
// SEQUENCE, even when bytes trail that SEQUENCE: a denied intermediate with a byte appended is
// denied (ca-certs' row 064), not merely refused as malformed.

test "tbs_deny_refuses_trailing_byte_intermediate" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const line = try tbsLine(i1_pem);
    try loadStore(&cb, .{ .format = "mavergreen-trust 2\n", .keychain = r1_pem, .deny = &line });
    const leaf = try derOf(leaf_i1_pem);
    defer testing.allocator.free(leaf);
    const intermediate = try withTrailingByte(i1_pem);
    defer testing.allocator.free(intermediate);
    try testing.expectEqual(flight.Verdict.denied, try verdictOfDer(&.{ leaf, intermediate }, .{ .bundle = &cb }));
}

const format3 = "mavergreen-trust 3\n";

test "scoped_grammar" {
    const row = "host a_1-b.test sha1 ".* ++ @as([40]u8, @splat('a'));
    try expectLoads(.{ .format = format3, .deny = &row });
    const longest = "host ".* ++ @as([253]u8, @splat('a')) ++ " sha1 " ++ @as([40]u8, @splat('0'));
    try expectLoads(.{ .format = format3, .deny = longest });
    try expectBroken(.{ .deny = &row }, "deny", "malformed line 1");
    try expectBroken(.{ .format = "mavergreen-trust 2", .deny = &row }, "deny", "malformed line 1");
    for ([_][]const u8{
        ("host  sha1 " ++ @as([40]u8, @splat('0'))),
        ("host " ++ @as([254]u8, @splat('a')) ++ " sha1 " ++ @as([40]u8, @splat('0'))),
        ("host A sha1 " ++ @as([40]u8, @splat('0'))),
        ("host a. sha1 " ++ @as([40]u8, @splat('0'))),
        ("host *.a sha1 " ++ @as([40]u8, @splat('0'))),
        ("host a  sha1 " ++ @as([40]u8, @splat('0'))),
        ("host a sha1  " ++ @as([40]u8, @splat('0'))),
        ("host a sha1 " ++ @as([40]u8, @splat('A'))),
        ("host a sha256 " ++ @as([63]u8, @splat('0'))),
        ("host a tbs-sha256 " ++ @as([65]u8, @splat('0'))),
        ("host a md5 " ++ @as([32]u8, @splat('0'))),
    }) |bad| try expectBroken(.{ .format = format3, .deny = bad }, "deny", "malformed line 1");
}

test "scoped_identity" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "host other.test " ++ try sha256Line(leaf_r1_pem);
    try loadStore(&cb, .{ .format = format3, .keychain = r1_pem, .deny = deny });
    const ca: flight.CaMode = .{ .bundle = &cb };
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem, host, ca, null));
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, "OtHeR.Test.", ca, null));
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, null, ca, null));
    const leaf = try derOf(leaf_r1_pem);
    defer testing.allocator.free(leaf);
    try testing.expect(!cb.deniedForHost(leaf, "sub.other.test"));
    try testing.expect(!cb.deniedForHost(leaf, "other.test.."));
    try loadStore(&cb, .{ .format = "mavergreen-trust 2", .keychain = r1_pem });
    try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem, null, ca, null));
}

test "scoped_anchor" {
    var caller = try bundleOf(testing.allocator, "trust-certs/r1.pem");
    defer caller.deinit(testing.allocator);
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "host other.test " ++ try sha1Line(r1_pem);
    try loadStore(&cb, .{ .format = format3, .keychain = r1_pem, .deny = deny });
    try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_r1_pem));
    for ([_]*Bundle{ &caller, &cb }) |roots| {
        const ca: flight.CaMode = .{ .bundle = roots };
        try testing.expectEqual(flight.Verdict.accept, try verdictOf(leaf_r1_pem, host, ca, &cb));
        try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, "OTHER.test.", ca, &cb));
        try testing.expectEqual(flight.Verdict.denied, try verdictOf(leaf_r1_pem, null, ca, &cb));
    }
}

test "scoped_pin" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "host trust-case.test " ++ try tbsLine(r1_pem);
    try loadStore(&cb, .{ .format = format3, .deny = deny });
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(r1_pem, null, .self_signed, &cb));
    try testing.expectEqual(flight.Verdict.denied, try verdictOf(r1_pem, host, .self_signed, &cb));
}

test "scoped_shadow_and_expiry" {
    var cb: Bundle = .empty;
    defer cb.deinit(testing.allocator);
    const deny = "host trust-case.test " ++ try sha256Line(shadow_a_pem) ++ "\nhost trust-case.test " ++ try sha256Line(expired_root_pem);
    for ([_][]const u8{ shadow_a_pem ++ shadow_b_pem ++ expired_root_pem, shadow_b_pem ++ shadow_a_pem ++ expired_root_pem }) |roots| {
        try loadStore(&cb, .{ .format = format3, .keychain = roots, .deny = deny });
        try verifyAnchorOf(&cb, leaf_shadow_b_pem);
        try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_shadow_a_pem));
        try testing.expectError(error.CertificateDenied, verifyAnchorOf(&cb, leaf_expired_root_pem));
        try testing.expect((try verdictOf(leaf_expired_root_pem, "other.test", .{ .bundle = &cb }, null)) == .untrusted);
        const leaf = try derOf(leaf_shadow_b_pem);
        defer testing.allocator.free(leaf);
        const after_expiry: std.Io.Timestamp = .{ .nanoseconds = @as(i96, 4102444800 + 86400) * std.time.ns_per_s };
        const verdict = try flight.verifyChainsAt(testing.allocator, testing.io, &.{&.{leaf}}, host, .{ .bundle = &cb }, null, after_expiry);
        try testing.expect(verdict == .untrusted);
    }
}
