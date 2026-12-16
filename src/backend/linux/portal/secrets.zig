//! The client's side of the Secret Service, `org.freedesktop.secrets` on
//! the session bus, which GNOME Keyring, KWallet and KeePassXC serve and
//! which libsecret speaks: a secret stored under a label with attributes,
//! found again by the attributes, and deleted. The Secret Service API,
//! draft 0.2.
//!
//! A secret crosses the bus only inside a session of the algorithm
//! `dh-ietf1024-sha256-aes128-cbc-pkcs7`: the two ends agree on a key by a
//! Diffie-Hellman exchange in the 1024-bit group of RFC 2409, section 6.2,
//! with the generator 2, take 16 bytes of it through HKDF with SHA-256 and
//! neither salt nor info, and encrypt each secret with AES-128 in CBC with
//! PKCS#7 padding under an initialization vector of its own. `KeyPair`
//! does the exchange with `std.crypto.ff`, in the shape of
//! `std.crypto.dh.X25519.KeyPair` (std/crypto/25519/x25519.zig), and
//! `encrypt` and `decrypt` chain the blocks of `std.crypto.core.aes`,
//! since std has no CBC of its own. This client opens no `plain` session,
//! which would put a secret's bytes on the bus for every program that
//! monitors it.
//!
//! `Client.run` makes the calls of one request one after another, each
//! through the `caller` it is handed, which sends a call and waits for its
//! reply, as `dbus.Connection.waitReply` takes a handler for what arrives
//! meanwhile. A service that must ask the person first, to unlock a
//! keyring, answers with the path of a prompt, and `run` returns it: the
//! caller shows it with `showPrompt` and runs the request again when the
//! prompt's `Completed` arrives.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const crypto = std.crypto;
const Aes128 = crypto.core.aes.Aes128;
const HkdfSha256 = crypto.kdf.hkdf.HkdfSha256;

const dbus = @import("dbus");
const Decoder = dbus.Decoder;
const Encoder = dbus.Encoder;
const Message = dbus.Message;
const zui = @import("zui");
const desktop = zui.desktop;

const requests = @import("requests.zig");

pub const service_name = "org.freedesktop.secrets";
pub const service_path = "/org/freedesktop/secrets";
/// The collection a program stores in when it names none, which a service
/// keeps under this alias.
pub const default_collection = service_path ++ "/aliases/default";
pub const service_interface = "org.freedesktop.Secret.Service";
pub const collection_interface = "org.freedesktop.Secret.Collection";
pub const item_interface = "org.freedesktop.Secret.Item";
pub const prompt_interface = "org.freedesktop.Secret.Prompt";
pub const algorithm = "dh-ietf1024-sha256-aes128-cbc-pkcs7";
pub const label_property = "org.freedesktop.Secret.Item.Label";
pub const attributes_property = "org.freedesktop.Secret.Item.Attributes";
pub const is_locked_error = "org.freedesktop.Secret.Error.IsLocked";
/// The path a service gives where it needs no prompt.
pub const no_prompt = "/";
/// What zui says a secret's bytes are, as libsecret does for a password.
pub const content_type = "text/plain";

/// The rule that routes to a connection the end of every prompt.
pub const completed_rule = "type='signal',interface='" ++ prompt_interface ++ "',member='Completed'";

/// The length of the session's AES key, and of a block and an
/// initialization vector.
pub const key_length = 16;
pub const block_length = 16;

/// The prime of the Second Oakley Group, 2^1024 - 2^960 - 1 + 2^64 *
/// (floor(2^894 * pi) + 129093), big-endian.
const prime = [_]u8{
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xC9, 0x0F, 0xDA, 0xA2, 0x21, 0x68, 0xC2, 0x34,
    0xC4, 0xC6, 0x62, 0x8B, 0x80, 0xDC, 0x1C, 0xD1, 0x29, 0x02, 0x4E, 0x08, 0x8A, 0x67, 0xCC, 0x74,
    0x02, 0x0B, 0xBE, 0xA6, 0x3B, 0x13, 0x9B, 0x22, 0x51, 0x4A, 0x08, 0x79, 0x8E, 0x34, 0x04, 0xDD,
    0xEF, 0x95, 0x19, 0xB3, 0xCD, 0x3A, 0x43, 0x1B, 0x30, 0x2B, 0x0A, 0x6D, 0xF2, 0x5F, 0x14, 0x37,
    0x4F, 0xE1, 0x35, 0x6D, 0x6D, 0x51, 0xC2, 0x45, 0xE4, 0x85, 0xB5, 0x76, 0x62, 0x5E, 0x7E, 0xC6,
    0xF4, 0x4C, 0x42, 0xE9, 0xA6, 0x37, 0xED, 0x6B, 0x0B, 0xFF, 0x5C, 0xB6, 0xF4, 0x06, 0xB7, 0xED,
    0xEE, 0x38, 0x6B, 0xFB, 0x5A, 0x89, 0x9F, 0xA5, 0xAE, 0x9F, 0x24, 0x11, 0x7C, 0x4B, 0x1F, 0xE6,
    0x49, 0x28, 0x66, 0x51, 0xEC, 0xE6, 0x53, 0x81, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
};

const Modulus = crypto.ff.Modulus(prime.len * 8);

/// One end's part in the exchange that gives a session its key.
pub const KeyPair = struct {
    /// What goes to the other end, big-endian.
    public_key: [public_length]u8,
    /// The exponent, which stays here.
    secret_key: [secret_length]u8,

    pub const public_length = prime.len;
    pub const secret_length = prime.len;

    /// A new, random key pair.
    pub fn generate(io: Io) KeyPair {
        var seed: [secret_length]u8 = undefined;
        io.random(&seed);
        return generateDeterministic(seed);
    }

    /// The key pair whose exponent is `seed` with its lowest bit set, so
    /// that it is never zero. Outside a test, call `generate`.
    pub fn generateDeterministic(seed: [secret_length]u8) KeyPair {
        var pair: KeyPair = .{ .public_key = undefined, .secret_key = seed };
        pair.secret_key[secret_length - 1] |= 1;
        const modulus = Modulus.fromBytes(&prime, .big) catch unreachable;
        const generator = Modulus.Fe.fromPrimitive(u8, modulus, 2) catch unreachable;
        const public = modulus.powWithEncodedExponent(generator, &pair.secret_key, .big) catch unreachable;
        public.toBytes(&pair.public_key, .big) catch unreachable;
        return pair;
    }

    /// The key of the session that this end and the one whose public key
    /// is `peer_public` share. A public key of 0, 1 or the prime less one,
    /// or one not below the prime, gives a key that anyone can tell, and
    /// is refused.
    pub fn sharedKey(pair: *const KeyPair, peer_public: []const u8) error{WeakPublicKey}![key_length]u8 {
        const modulus = Modulus.fromBytes(&prime, .big) catch unreachable;
        const peer = Modulus.Fe.fromBytes(modulus, peer_public, .big) catch return error.WeakPublicKey;
        if (peer.isZero() or modulus.isOne(peer) or modulus.isMinusOne(peer)) return error.WeakPublicKey;
        const shared = modulus.powWithEncodedExponent(peer, &pair.secret_key, .big) catch unreachable;
        // Padded to the length of the prime, as libsecret pads it.
        var bytes: [prime.len]u8 = undefined;
        defer crypto.secureZero(u8, &bytes);
        shared.toBytes(&bytes, .big) catch unreachable;
        var prk = HkdfSha256.extract("", &bytes);
        defer crypto.secureZero(u8, &prk);
        var key: [key_length]u8 = undefined;
        HkdfSha256.expand(&key, "", prk);
        return key;
    }
};

/// `plain` under `key` in CBC from `iv`, padded as PKCS#7 pads, which
/// `gpa` allocates.
pub fn encrypt(gpa: Allocator, key: [key_length]u8, iv: [block_length]u8, plain: []const u8) Allocator.Error![]u8 {
    const padding: u8 = @intCast(block_length - plain.len % block_length);
    const sealed = try gpa.alloc(u8, plain.len + padding);
    const cipher = Aes128.initEnc(key);
    var previous = iv;
    var block: [block_length]u8 = undefined;
    defer crypto.secureZero(u8, &block);
    var at: usize = 0;
    while (at < sealed.len) : (at += block_length) {
        const rest = plain[@min(at, plain.len)..];
        const taken = @min(rest.len, block_length);
        @memcpy(block[0..taken], rest[0..taken]);
        @memset(block[taken..], padding);
        for (&block, previous) |*byte, chained| byte.* ^= chained;
        cipher.encrypt(sealed[at..][0..block_length], &block);
        previous = sealed[at..][0..block_length].*;
    }
    return sealed;
}

pub const DecryptError = error{
    /// The bytes are no whole number of blocks, or their padding is not
    /// PKCS#7, as when the two ends hold different keys.
    InvalidCiphertext,
} || Allocator.Error;

/// What `encrypt` sealed, which `gpa` allocates and the caller wipes.
pub fn decrypt(gpa: Allocator, key: [key_length]u8, iv: [block_length]u8, sealed: []const u8) DecryptError![]u8 {
    if (sealed.len == 0 or sealed.len % block_length != 0) return error.InvalidCiphertext;
    const padded = try gpa.alloc(u8, sealed.len);
    defer {
        crypto.secureZero(u8, padded);
        gpa.free(padded);
    }
    const cipher = Aes128.initDec(key);
    var previous = iv;
    var at: usize = 0;
    while (at < sealed.len) : (at += block_length) {
        const block = sealed[at..][0..block_length];
        cipher.decrypt(padded[at..][0..block_length], block);
        for (padded[at..][0..block_length], previous) |*byte, chained| byte.* ^= chained;
        previous = block.*;
    }
    const padding = padded[padded.len - 1];
    if (padding == 0 or padding > block_length) return error.InvalidCiphertext;
    for (padded[padded.len - padding ..]) |byte| if (byte != padding) return error.InvalidCiphertext;
    return gpa.dupe(u8, padded[0 .. padded.len - padding]);
}

/// Writes attributes as `a{ss}`.
pub fn writeAttributes(out: *Encoder, attributes: []const desktop.Secret.Attribute) Allocator.Error!void {
    const entries = try out.beginArray(.dict_entry_begin);
    for (attributes) |attribute| {
        try out.beginStruct();
        try out.writeString(attribute.name);
        try out.writeString(attribute.value);
    }
    out.endArray(entries);
}

/// How far one run of a request came.
pub const Outcome = union(enum) {
    /// The service answered.
    done: desktop.SecretAnswered.Result,
    /// The service unlocked what was locked without asking the person.
    /// The request runs again.
    again,
    /// The service must ask the person first.
    prompt: Prompt,

    pub const Prompt = struct {
        /// The path of the prompt, which the caller frees.
        path: []u8,
        /// What the prompt's success means for the request.
        after: After,
    };

    pub const After = enum {
        /// What was locked is unlocked, and the request runs again.
        retry,
        /// The secret is stored.
        stored,
        /// The secret is deleted.
        deleted,
    };

    fn fail(err: desktop.ServiceError) Outcome {
        return .{ .done = .{ .failed = err } };
    }
};

/// What a program's connection keeps of its session with the service.
pub const Client = struct {
    gpa: Allocator,
    io: Io,
    /// The session's path, once the service opened one.
    session_path: ?[]u8 = null,
    key: [key_length]u8 = undefined,

    pub fn deinit(client: *Client) void {
        crypto.secureZero(u8, &client.key);
        if (client.session_path) |path| client.gpa.free(path);
        client.* = undefined;
    }

    /// Makes the calls of `request`, a `.store`, a `.lookup` or a
    /// `.delete`, through `caller`, which declares
    ///
    ///     connection(caller) *dbus.Connection
    ///     roundTrip(caller, serial: u32) !dbus.Message
    ///
    /// where `roundTrip` sends the call that was begun on the connection
    /// and returns its reply. An error is the caller's own, or
    /// `error.OutOfMemory`: what the service refuses is an outcome.
    pub fn run(client: *Client, caller: anytype, request: *const desktop.Request) !Outcome {
        if (try client.openSession(caller)) |err| return .fail(err);
        return switch (request.*) {
            .store => |*secret| client.store(caller, secret),
            .lookup => |attributes| client.lookup(caller, attributes),
            .delete => |attributes| client.delete(caller, attributes),
            .file, .link, .quit, .claim, .notify, .withdraw, .awake => unreachable,
        };
    }

    /// Asks the service to show the prompt at `path`, whose `Completed`
    /// the caller has asked the bus for with `completed_rule`. Returns why
    /// it could not, or null.
    pub fn showPrompt(client: *Client, caller: anytype, path: []const u8) !?desktop.ServiceError {
        _ = client;
        const connection = caller.connection();
        const serial = try connection.beginCall(service_name, path, prompt_interface, "Prompt", "s");
        // No window stands for the prompt's parent.
        try connection.out.writeString("");
        const reply = try caller.roundTrip(serial);
        return requests.errorOf(&reply);
    }

    /// Opens the session, once. Returns why the service opened none, or
    /// null. What the service refuses is a value here and no error of the
    /// call, since an error would end the caller's task.
    fn openSession(client: *Client, caller: anytype) !?desktop.ServiceError {
        const refused: ?desktop.ServiceError = error.Refused;
        if (client.session_path != null) return null;
        var pair: KeyPair = .generate(client.io);
        defer crypto.secureZero(u8, &pair.secret_key);
        const connection = caller.connection();
        const serial = try connection.beginCall(service_name, service_path, service_interface, "OpenSession", "sv");
        try connection.out.writeString(algorithm);
        try connection.out.beginVariant("ay");
        try connection.out.writeBytes(&pair.public_key);
        const reply = try caller.roundTrip(serial);
        if (requests.errorOf(&reply)) |err| return @as(?desktop.ServiceError, err);
        if (!std.mem.eql(u8, reply.signature, "vo")) return refused;
        var body = reply.decoder();
        const contents = body.readVariant() catch return refused;
        if (!std.mem.eql(u8, contents, "ay")) return refused;
        const peer_public = body.readBytes() catch return refused;
        const path = body.readObjectPath() catch return refused;
        client.key = pair.sharedKey(peer_public) catch return refused;
        client.session_path = try client.gpa.dupe(u8, path);
        return null;
    }

    fn store(client: *Client, caller: anytype, secret: *const desktop.Secret) !Outcome {
        const gpa = client.gpa;
        var iv: [block_length]u8 = undefined;
        client.io.random(&iv);
        const sealed = try encrypt(gpa, client.key, iv, secret.bytes);
        defer gpa.free(sealed);
        const connection = caller.connection();
        const out = &connection.out;
        const serial = try connection.beginCall(service_name, default_collection, collection_interface, "CreateItem", "a{sv}(oayays)b");
        const properties = try out.beginArray(.dict_entry_begin);
        try out.beginStruct();
        try out.writeString(label_property);
        try out.beginVariant("s");
        try out.writeString(secret.label);
        try out.beginStruct();
        try out.writeString(attributes_property);
        try out.beginVariant("a{ss}");
        try writeAttributes(out, secret.attributes);
        out.endArray(properties);
        try out.beginStruct();
        try out.writeObjectPath(client.session_path.?);
        try out.writeBytes(&iv);
        try out.writeBytes(sealed);
        try out.writeString(content_type);
        // A secret with the same attributes is replaced.
        try out.writeBoolean(true);
        const reply = try caller.roundTrip(serial);
        if (reply.kind == .@"error" and std.mem.eql(u8, reply.error_name.?, is_locked_error)) {
            return client.unlock(caller, default_collection);
        }
        if (requests.errorOf(&reply)) |err| return .fail(err);
        if (!std.mem.eql(u8, reply.signature, "oo")) return .fail(error.Refused);
        var body = reply.decoder();
        _ = body.readObjectPath() catch return .fail(error.Refused);
        const prompt = body.readObjectPath() catch return .fail(error.Refused);
        if (std.mem.eql(u8, prompt, no_prompt)) return .{ .done = .stored };
        return .{ .prompt = .{ .path = try gpa.dupe(u8, prompt), .after = .stored } };
    }

    fn lookup(client: *Client, caller: anytype, attributes: []const desktop.Secret.Attribute) !Outcome {
        const gpa = client.gpa;
        const item = switch (try client.search(caller, attributes)) {
            .failed => |err| return .fail(err),
            .none => return .{ .done = .missing },
            .locked => |path| {
                defer gpa.free(path);
                return client.unlock(caller, path);
            },
            .unlocked => |path| path,
        };
        defer gpa.free(item);
        const connection = caller.connection();
        const serial = try connection.beginCall(service_name, item, item_interface, "GetSecret", "o");
        try connection.out.writeObjectPath(client.session_path.?);
        const reply = try caller.roundTrip(serial);
        if (requests.errorOf(&reply)) |err| return .fail(err);
        if (!std.mem.eql(u8, reply.signature, "(oayays)")) return .fail(error.Refused);
        var body = reply.decoder();
        body.beginStruct() catch return .fail(error.Refused);
        _ = body.readObjectPath() catch return .fail(error.Refused);
        const iv = body.readBytes() catch return .fail(error.Refused);
        const sealed = body.readBytes() catch return .fail(error.Refused);
        if (iv.len != block_length) return .fail(error.Refused);
        const bytes = decrypt(gpa, client.key, iv[0..block_length].*, sealed) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidCiphertext => return .fail(error.Refused),
        };
        return .{ .done = .{ .found = bytes } };
    }

    fn delete(client: *Client, caller: anytype, attributes: []const desktop.Secret.Attribute) !Outcome {
        const gpa = client.gpa;
        // One secret has the attributes, since storing replaces. Another
        // program may have stored more with them, and each goes.
        var deleted: u32 = 0;
        while (deleted < 64) : (deleted += 1) {
            const item = switch (try client.search(caller, attributes)) {
                .failed => |err| return .fail(err),
                .none => break,
                .locked => |path| {
                    defer gpa.free(path);
                    return client.unlock(caller, path);
                },
                .unlocked => |path| path,
            };
            defer gpa.free(item);
            const connection = caller.connection();
            const serial = try connection.beginCall(service_name, item, item_interface, "Delete", "");
            const reply = try caller.roundTrip(serial);
            if (requests.errorOf(&reply)) |err| return .fail(err);
            if (!std.mem.eql(u8, reply.signature, "o")) return .fail(error.Refused);
            var body = reply.decoder();
            const prompt = body.readObjectPath() catch return .fail(error.Refused);
            if (!std.mem.eql(u8, prompt, no_prompt)) return .{ .prompt = .{ .path = try gpa.dupe(u8, prompt), .after = .deleted } };
        }
        return .{ .done = if (deleted == 0) .missing else .deleted };
    }

    const Found = union(enum) {
        failed: desktop.ServiceError,
        none,
        /// The path of the first item that is unlocked, or, when every one
        /// is locked, of the first of those. The caller frees it.
        unlocked: []u8,
        locked: []u8,
    };

    fn search(client: *Client, caller: anytype, attributes: []const desktop.Secret.Attribute) !Found {
        const connection = caller.connection();
        const serial = try connection.beginCall(service_name, service_path, service_interface, "SearchItems", "a{ss}");
        try writeAttributes(&connection.out, attributes);
        const reply = try caller.roundTrip(serial);
        if (requests.errorOf(&reply)) |err| return .{ .failed = err };
        if (!std.mem.eql(u8, reply.signature, "aoao")) return .{ .failed = error.Refused };
        var body = reply.decoder();
        const unlocked = firstPath(&body) catch return .{ .failed = error.Refused };
        const locked = firstPath(&body) catch return .{ .failed = error.Refused };
        if (unlocked) |path| return .{ .unlocked = try client.gpa.dupe(u8, path) };
        if (locked) |path| return .{ .locked = try client.gpa.dupe(u8, path) };
        return .none;
    }

    /// Asks the service to unlock the item or the collection at `path`.
    fn unlock(client: *Client, caller: anytype, path: []const u8) !Outcome {
        const connection = caller.connection();
        const serial = try connection.beginCall(service_name, service_path, service_interface, "Unlock", "ao");
        const paths = try connection.out.beginArray(.object_path);
        try connection.out.writeObjectPath(path);
        connection.out.endArray(paths);
        const reply = try caller.roundTrip(serial);
        if (requests.errorOf(&reply)) |err| return .fail(err);
        if (!std.mem.eql(u8, reply.signature, "aoo")) return .fail(error.Refused);
        var body = reply.decoder();
        _ = firstPath(&body) catch return .fail(error.Refused);
        const prompt = body.readObjectPath() catch return .fail(error.Refused);
        if (std.mem.eql(u8, prompt, no_prompt)) return .again;
        return .{ .prompt = .{ .path = try client.gpa.dupe(u8, prompt), .after = .retry } };
    }
};

/// Reads an array of object paths, `ao`, and returns its first, or null
/// for an empty one.
fn firstPath(body: *Decoder) Decoder.Error!?[]const u8 {
    var first: ?[]const u8 = null;
    const paths = try body.beginArray(.object_path);
    while (body.hasNext(paths)) {
        const path = try body.readObjectPath();
        if (first == null) first = path;
    }
    try body.endArray(paths);
    return first;
}

/// Reads the body of a prompt's `Completed`, `bv`: whether the person
/// dismissed it.
pub fn readCompleted(message: *const Message) Decoder.Error!bool {
    var body = message.decoder();
    return body.readBoolean();
}

const testing = std.testing;

test "the two ends of an exchange derive one key, whatever the length a public key is sent in" {
    const ours: KeyPair = .generateDeterministic(@splat(0x5a));
    var seed: [KeyPair.secret_length]u8 = @splat(0);
    seed[0] = 0x13;
    seed[100] = 0x77;
    const theirs: KeyPair = .generateDeterministic(seed);
    try testing.expect(!std.mem.eql(u8, &ours.public_key, &theirs.public_key));
    const key = try ours.sharedKey(&theirs.public_key);
    try testing.expectEqualSlices(u8, &key, &try theirs.sharedKey(&ours.public_key));
    // The key that Python's `pow`, `hmac` and `hashlib` give for the two
    // exponents: 2 to both, modulo the prime, padded to 128 bytes, then
    // HKDF with SHA-256, a salt of 32 zero bytes and no info.
    try testing.expectEqualSlices(u8, &.{ 0xbb, 0x2e, 0x48, 0xa9, 0x6e, 0x3e, 0xb4, 0xed, 0x76, 0x60, 0xcf, 0x90, 0x66, 0x6b, 0x25, 0x04 }, &key);
    try testing.expectEqualSlices(u8, &.{ 0x4a, 0xc4, 0x03, 0xc2, 0x7b, 0x82, 0xce, 0x57 }, theirs.public_key[0..8]);
    // A service may strip a public key's leading zeros or pad it further.
    const padded = [_]u8{ 0, 0 } ++ theirs.public_key;
    try testing.expectEqualSlices(u8, &key, &try ours.sharedKey(&padded));
    const other: KeyPair = .generateDeterministic(@splat(0x21));
    try testing.expect(!std.mem.eql(u8, &key, &try ours.sharedKey(&other.public_key)));
}

test "the exponent 1 gives the generator, and a public key that gives the key away is refused" {
    const one: KeyPair = .generateDeterministic(@splat(0));
    try testing.expectEqual(2, one.public_key[KeyPair.public_length - 1]);
    try testing.expect(std.mem.allEqual(u8, one.public_key[0 .. KeyPair.public_length - 1], 0));

    const ours: KeyPair = .generateDeterministic(@splat(0x5a));
    var less_one = prime;
    less_one[prime.len - 1] -= 1;
    for ([_][]const u8{ &.{}, &.{0}, &.{1}, &less_one, &prime, &(prime ++ [_]u8{0}) }) |weak| {
        try testing.expectError(error.WeakPublicKey, ours.sharedKey(weak));
    }
}

test "AES-128 in CBC gives the first block of NIST SP 800-38A, F.2.1, and decrypts what it encrypted" {
    const key = [_]u8{ 0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6, 0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c };
    const iv = [_]u8{ 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f };
    const plain = [_]u8{ 0x6b, 0xc1, 0xbe, 0xe2, 0x2e, 0x40, 0x9f, 0x96, 0xe9, 0x3d, 0x7e, 0x11, 0x73, 0x93, 0x17, 0x2a };
    const sealed = try encrypt(testing.allocator, key, iv, &plain);
    defer testing.allocator.free(sealed);
    // A whole block of padding follows a whole block of text.
    try testing.expectEqual(32, sealed.len);
    try testing.expectEqualSlices(u8, &.{ 0x76, 0x49, 0xab, 0xac, 0x81, 0x19, 0xb2, 0x46, 0xce, 0xe9, 0x8e, 0x9b, 0x12, 0xe9, 0x19, 0x7d }, sealed[0..16]);
    const opened = try decrypt(testing.allocator, key, iv, sealed);
    defer testing.allocator.free(opened);
    try testing.expectEqualSlices(u8, &plain, opened);

    for ([_][]const u8{ "", "a", "fifteen bytes..", "seventeen bytes.." }) |text| {
        const each = try encrypt(testing.allocator, key, iv, text);
        defer testing.allocator.free(each);
        try testing.expectEqual(text.len / block_length * block_length + block_length, each.len);
        const back = try decrypt(testing.allocator, key, iv, each);
        defer testing.allocator.free(back);
        try testing.expectEqualStrings(text, back);
    }
}

test "what another key sealed, and what is no whole block, does not decrypt" {
    const key: [key_length]u8 = @splat(7);
    const iv: [block_length]u8 = @splat(9);
    const sealed = try encrypt(testing.allocator, key, iv, "a made-up secret");
    defer testing.allocator.free(sealed);
    var other = key;
    other[0] ^= 1;
    try testing.expectError(error.InvalidCiphertext, decrypt(testing.allocator, other, iv, sealed));
    try testing.expectError(error.InvalidCiphertext, decrypt(testing.allocator, key, iv, sealed[0 .. sealed.len - 1]));
    try testing.expectError(error.InvalidCiphertext, decrypt(testing.allocator, key, iv, ""));
}
