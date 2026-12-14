//! The probe tests/trust-consumer-test.sh runs ca-certs' consumer table through: it loads a trust store
//! with std's own loaders and verifies a chain with std.crypto.tls.Client, through trust_flight.zig's
//! in-memory flight. stdout is the verdict line; stderr is only what std writes.
//!
//!   trust_probe store DIR CHAIN [--self-signed] [--no-host]
//!       loadCompiledTrust(DIR) (a broken store still runs); .bundle with that bundle, or with
//!       --self-signed, .self_signed with it as trust_store. The host is trust-case.test unless --no-host.
//!   trust_probe root ROOT UID CHAIN     loadSystemTrust(ROOT, UID): `absent`, or the verdict through .bundle
//!   trust_probe rescan-at ROOT CHAIN    (Darwin) rescanMacAt(ROOT), then the verdict through .bundle
//!   trust_probe installed               (Darwin) Bundle.rescan: `<trust> <anchor count>`
//!   trust_probe process-self-signed CHAIN   (Darwin) .self_signed with no trust_store and no host
//!   trust_probe tbs-sha256 PEM          the format-2 deny line for the first certificate in PEM
//!
//! A verdict is `accept`, `refuse untrusted <error>`, `refuse denied` or `refuse store-broken`. Exit 0
//! for accept and information, 1 for a refusal, 2 when the probe itself fails, which includes the
//! flight failing to calibrate (leaf-r1 with no verification must be accepted).
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Bundle = std.crypto.Certificate.Bundle;
const der = std.crypto.Certificate.der;
const flight = @import("trust_flight.zig");

const host = "trust-case.test";
const leaf_r1_pem = @embedFile("trust-certs/leaf-r1.pem");
const is_mac = switch (builtin.os.tag) {
    .macos, .maccatalyst => true,
    else => false,
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    return probe(gpa, io, args[1..]) catch |err| {
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "trust_probe: {s}\n", .{@errorName(err)}) catch "trust_probe: failed\n";
        Io.File.stderr().writeStreamingAll(io, line) catch {};
        return 2;
    };
}

fn probe(gpa: Allocator, io: Io, args: []const [:0]const u8) !u8 {
    try calibrate(gpa, io);
    if (args.len == 0) return error.Usage;
    const command = args[0];
    var cb: Bundle = .empty;
    if (eql(command, "store")) {
        if (args.len < 3) return error.Usage;
        var self_signed = false;
        var host_name: ?[]const u8 = host;
        for (args[3..]) |flag| {
            if (eql(flag, "--self-signed")) {
                self_signed = true;
            } else if (eql(flag, "--no-host")) {
                host_name = null;
            } else return error.Usage;
        }
        cb.loadCompiledTrust(gpa, io, now(io), args[1]) catch |err| switch (err) {
            error.TrustStoreBroken => {},
            else => return err,
        };
        if (self_signed) return verdict(gpa, io, args[2], host_name, .self_signed, &cb);
        return verdict(gpa, io, args[2], host_name, .{ .bundle = &cb }, null);
    }
    if (eql(command, "root")) {
        if (args.len != 4) return error.Usage;
        const uid = try std.fmt.parseInt(u32, args[2], 10);
        const found = Bundle.loadSystemTrust(&cb, gpa, io, now(io), args[1], uid) catch |err| switch (err) {
            error.TrustStoreBroken => .present,
            else => return err,
        };
        if (found == .absent) {
            try out(io, "absent\n");
            return 0;
        }
        return verdict(gpa, io, args[3], host, .{ .bundle = &cb }, null);
    }
    if (eql(command, "tbs-sha256")) {
        if (args.len != 2) return error.Usage;
        const chain = try readChain(gpa, io, args[1]);
        if (chain.len == 0) return error.NoCertificate;
        const d = chain[0];
        const cert = try der.Element.parse(d, 0);
        const tbs = try der.Element.parse(d, cert.slice.start);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(d[cert.slice.start..tbs.slice.end], &digest, .{});
        var buf: [128]u8 = undefined;
        try out(io, try std.fmt.bufPrint(&buf, "tbs-sha256 {s}\n", .{&std.fmt.bytesToHex(digest, .lower)}));
        return 0;
    }
    if (is_mac) {
        if (eql(command, "rescan-at")) {
            if (args.len != 3) return error.Usage;
            cb.rescanMacAt(gpa, io, now(io), args[1]) catch |err| switch (err) {
                error.TrustStoreBroken => {},
                else => return err,
            };
            return verdict(gpa, io, args[2], host, .{ .bundle = &cb }, null);
        }
        if (eql(command, "installed")) {
            if (args.len != 1) return error.Usage;
            cb.rescan(gpa, io, now(io)) catch |err| switch (err) {
                error.TrustStoreBroken => {},
                else => return err,
            };
            var buf: [64]u8 = undefined;
            try out(io, try std.fmt.bufPrint(&buf, "{s} {d}\n", .{ @tagName(cb.trust), cb.map.count() }));
            return 0;
        }
        if (eql(command, "process-self-signed")) {
            if (args.len != 2) return error.Usage;
            return verdict(gpa, io, args[1], null, .self_signed, null);
        }
    } else if (eql(command, "rescan-at") or eql(command, "installed") or eql(command, "process-self-signed")) {
        return error.DarwinOnly;
    }
    return error.Usage;
}

/// The flight must accept leaf-r1 with no verification, or no verdict it gives means anything.
fn calibrate(gpa: Allocator, io: Io) !void {
    const chain = try flight.derChainFromPem(gpa, leaf_r1_pem);
    const v = try flight.verifyChain(gpa, io, chain, host, .no_verification, null);
    if (v != .accept) return error.FlightDoesNotCalibrate;
}

fn verdict(
    gpa: Allocator,
    io: Io,
    chain_path: []const u8,
    host_name: ?[]const u8,
    ca: flight.CaMode,
    trust_store: ?*const Bundle,
) !u8 {
    const chain = try readChain(gpa, io, chain_path);
    switch (try flight.verifyChain(gpa, io, chain, host_name, ca, trust_store)) {
        .accept => {
            try out(io, "accept\n");
            return 0;
        },
        .untrusted => |err| {
            var buf: [256]u8 = undefined;
            try out(io, try std.fmt.bufPrint(&buf, "refuse untrusted {s}\n", .{@errorName(err)}));
        },
        .denied => try out(io, "refuse denied\n"),
        .store_broken => try out(io, "refuse store-broken\n"),
    }
    return 1;
}

fn readChain(gpa: Allocator, io: Io, path: []const u8) ![][]u8 {
    const pem = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
    return flight.derChainFromPem(gpa, pem);
}

fn now(io: Io) Io.Timestamp {
    return Io.Clock.real.now(io);
}

fn out(io: Io, bytes: []const u8) !void {
    try Io.File.stdout().writeStreamingAll(io, bytes);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
