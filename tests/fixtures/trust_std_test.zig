const std = @import("std");
const testing = std.testing;
const Bundle = std.crypto.Certificate.Bundle;
const flight = @import("trust_flight.zig");

const leaf_r1_pem = @embedFile("trust-certs/leaf-r1.pem");
const host = "trust-case.test";

comptime {
    _ = &flight.writeStore;
}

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
