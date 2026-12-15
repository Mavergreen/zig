//! Drives std.crypto.tls.Client.init through a TLS 1.2 server flight held in memory: a ServerHello, a
//! Certificate carrying the chain under test, and a ServerKeyExchange whose curve type is not named_curve.
//! The case certificates have no private keys, so the flight cannot complete; the client reaches the bad
//! ServerKeyExchange only once the chain is trusted, so error.TlsIllegalParameter means "accepted".
const std = @import("std");
const Allocator = std.mem.Allocator;
const Bundle = std.crypto.Certificate.Bundle;
const Client = std.crypto.tls.Client;

pub const CaMode = union(enum) { no_verification, self_signed, bundle: *Bundle };

pub const Verdict = union(enum) { accept, untrusted: anyerror, denied, store_broken };

pub const StoreFiles = struct {
    format: ?[]const u8 = "mavergreen-trust 1\n",
    deny: ?[]const u8 = "",
    keychain: ?[]const u8 = "",
    bundle: ?[]const u8 = "",
};

/// Each CERTIFICATE block of `pem` decoded, in order. Free with `freeChain`.
pub fn derChainFromPem(gpa: Allocator, pem: []const u8) ![][]u8 {
    const begin = "-----BEGIN CERTIFICATE-----";
    const end = "-----END CERTIFICATE-----";
    const b64 = std.base64.standard.decoderWithIgnore(" \t\r\n");
    var chain: std.ArrayList([]u8) = .empty;
    errdefer {
        for (chain.items) |der| gpa.free(der);
        chain.deinit(gpa);
    }
    var i: usize = 0;
    while (std.mem.findPos(u8, pem, i, begin)) |b| {
        const start = b + begin.len;
        const stop = std.mem.findPos(u8, pem, start, end) orelse return error.MissingEndCertificateMarker;
        i = stop + end.len;
        const text = pem[start..stop];
        const buf = try gpa.alloc(u8, b64.calcSizeUpperBound(text.len));
        defer gpa.free(buf);
        const n = try b64.decode(buf, text);
        const der = try gpa.dupe(u8, buf[0..n]);
        errdefer gpa.free(der);
        try chain.append(gpa, der);
    }
    return chain.toOwnedSlice(gpa);
}

pub fn freeChain(gpa: Allocator, chain: [][]u8) void {
    for (chain) |der| gpa.free(der);
    gpa.free(chain);
}

/// Runs the handshake against `chain`; `host == null` means no host verification. `trust_store` is
/// passed as `Options.trust_store`.
pub fn verifyChain(
    gpa: Allocator,
    io: std.Io,
    chain: []const []const u8,
    host: ?[]const u8,
    ca: CaMode,
    trust_store: ?*const Bundle,
) !Verdict {
    return verifyChains(gpa, io, &.{chain}, host, ca, trust_store);
}

/// As `verifyChain`, with one Certificate message for each of `chains`, in order.
pub fn verifyChains(
    gpa: Allocator,
    io: std.Io,
    chains: []const []const []const u8,
    host: ?[]const u8,
    ca: CaMode,
    trust_store: ?*const Bundle,
) !Verdict {
    return verifyChainsAt(gpa, io, chains, host, ca, trust_store, std.Io.Clock.real.now(io));
}

/// As `verifyChains`, with the handshake's clock reading `now`.
pub fn verifyChainsAt(
    gpa: Allocator,
    io: std.Io,
    chains: []const []const []const u8,
    host: ?[]const u8,
    ca: CaMode,
    trust_store: ?*const Bundle,
    now: std.Io.Timestamp,
) !Verdict {
    const input_bytes = try serverFlight(gpa, chains);
    defer gpa.free(input_bytes);
    var input: std.Io.Reader = .fixed(input_bytes);
    var discarding: std.Io.Writer.Discarding = .init(&.{});
    const entropy: [Client.Options.entropy_len]u8 = @splat(0x42);
    var lock: std.Io.RwLock = .init;

    const options: Client.Options = .{
        .host = if (host) |h| .{ .explicit = h } else .no_verification,
        .ca = switch (ca) {
            .no_verification => .no_verification,
            .self_signed => .self_signed,
            .bundle => |b| .{ .bundle = .{ .gpa = gpa, .io = io, .lock = &lock, .bundle = b } },
        },
        .write_buffer = &.{},
        .read_buffer = &.{},
        .entropy = &entropy,
        .realtime_now = now,
        .trust_store = trust_store,
    };

    _ = Client.init(&input, &discarding.writer, options) catch |err| {
        const name = @errorName(err);
        if (std.mem.eql(u8, name, "TlsIllegalParameter")) return .accept;
        if (std.mem.eql(u8, name, "CertificateDenied")) return .denied;
        if (std.mem.eql(u8, name, "TrustStoreBroken")) return .store_broken;
        if (std.mem.eql(u8, name, "TlsCertificateNotVerified") or std.mem.startsWith(u8, name, "Certificate"))
            return .{ .untrusted = err };
        return err;
    };
    return error.HandshakeCompletedWithoutKeys;
}

/// Cleartext records (a ServerHello, a Certificate for each of `chains`, a ServerKeyExchange),
/// zero-padded to at least `Client.min_buffer_len`.
fn serverFlight(gpa: Allocator, chains: []const []const []const u8) ![]u8 {
    const hello_body = 2 + 32 + 1 + 2 + 1;
    const key_exchange_body = [_]u8{ 0x00, 0x00, 0x17, 0x00 };
    var flight_len: usize = (5 + 4 + hello_body) + (5 + 4 + key_exchange_body.len);
    for (chains) |chain| {
        const cert_body = certificateBody(chain);
        if (4 + cert_body > std.crypto.tls.max_ciphertext_inner_record_len) return error.ChainTooLargeForOneRecord;
        flight_len += 5 + 4 + cert_body;
    }

    const buf = try gpa.alloc(u8, @max(flight_len, Client.min_buffer_len));
    errdefer gpa.free(buf);
    @memset(buf, 0);
    var w: std.Io.Writer = .fixed(buf);

    try handshakeHeader(&w, 0x02, hello_body);
    try w.writeAll(&.{ 0x03, 0x03 });
    try w.splatByteAll(0x01, 32);
    try w.writeAll(&.{ 0x00, 0xc0, 0x2f, 0x00 });

    for (chains) |chain| {
        const cert_body = certificateBody(chain);
        try handshakeHeader(&w, 0x0b, cert_body);
        try w.writeInt(u24, @intCast(cert_body - 3), .big);
        for (chain) |der| {
            try w.writeInt(u24, @intCast(der.len), .big);
            try w.writeAll(der);
        }
    }

    try handshakeHeader(&w, 0x0c, key_exchange_body.len);
    try w.writeAll(&key_exchange_body);
    return buf;
}

fn certificateBody(chain: []const []const u8) usize {
    var certs_len: usize = 0;
    for (chain) |der| certs_len += 3 + der.len;
    return 3 + certs_len;
}

fn handshakeHeader(w: *std.Io.Writer, handshake_type: u8, body_len: usize) !void {
    try w.writeAll(&.{ 0x16, 0x03, 0x03 });
    try w.writeInt(u16, @intCast(4 + body_len), .big);
    try w.writeByte(handshake_type);
    try w.writeInt(u24, @intCast(body_len), .big);
}

pub fn writeStore(dir: std.Io.Dir, io: std.Io, files: StoreFiles) !void {
    const named = [_]struct { []const u8, ?[]const u8 }{
        .{ "format", files.format },
        .{ "deny", files.deny },
        .{ "keychain-anchors.pem", files.keychain },
        .{ "bundle-anchors.pem", files.bundle },
    };
    for (named) |f| if (f[1]) |data| try dir.writeFile(io, .{ .sub_path = f[0], .data = data });
}
