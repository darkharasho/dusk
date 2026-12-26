# Pairing From a Phone Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A phone with no prior relationship to a host mints an identity, shows a PIN, and comes out paired — with the host itself confirming it over TLS.

**Architecture:** `dusk-core::pairing` already speaks Sunshine's handshake and is proved against a real host. This exposes it through the C ABI and wraps it in Swift. The device mints its certificate and a stable `uniqueid` together and keeps both in the Keychain; the ABI probes `serverinfo` to choose the hash the host wants, so Swift never has to know about `HashAlgo`. The call blocks for as long as the person takes to type the PIN, so the PIN is generated and shown *before* it is made.

**Tech Stack:** Rust (`dusk-core`, `dusk-ffi` — no new dependencies), Swift 6 (`ios/DuskKit`, Swift Testing), a C header maintained by hand.

**Spec:** `docs/superpowers/specs/2026-12-18-ios-client-design.md`

**Scope:** Milestone 1 of four. The grid, the moonlight-ios fork and touch input are not in this plan; see `docs/ios.md` for the ordering and why the fork sits last.

## Global Constraints

- **Mint once.** Anything that creates a `ClientIdentity` reads the store first. A second certificate is a second client to every host and silently drops every pairing. `EphemeralIdentityStore` is for tests and previews and is never reached by a fallback.
- **The private key never leaves the Keychain** except to be handed to `dusk-ffi` for a single call. It is never logged, never written to a file, never in an error string or a `Debug` output. `ClientIdentity`'s hand-written `Debug` already redacts it; nothing added here may undo that.
- **One `uniqueid` per device, forever.** Sunshine keys its paired-client list on it and every later request must carry the same one. It is minted with the identity and stored with it.
- **A wrong PIN is its own outcome.** `PairError::WrongPin` is the only failure worth offering a retry for, and it must survive the ABI as something Swift can branch on — not collapse into a string.
- **Existing ABI contract holds:** every call returns NUL-terminated UTF-8 JSON the caller frees with `dusk_string_free`; a null return means the arguments were unusable; everything else is `{"ok":false,"error":"…"}`. Calls block.
- **No new crate dependencies.** Everything needed is in the tree.
- **The UI never names Sunshine or Moonlight.**
- Backend checks before a task is done: `cd src-tauri && cargo fmt --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace`. Swift checks: `cd ios/DuskKit && swift build && swift test`, plus `swift build --triple arm64-apple-ios` so the iOS slice is known to compile.
- **Anything behind `cfg(target_os = "linux")` is only checked by CI.** Nothing in this plan should be, but if a task adds one, say so in its verify step.
- Commits end with `Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>`. Commit signing needs the owner's prompt; `git -c commit.gpgsign=false commit` works from an agent session in this repo.

## Review Focus

- **Minting twice.** The failure is silent and expensive: the app looks fine and every host has quietly forgotten it. Pinned in Task 2 (`an_identity_is_minted_once_and_then_read`) and Task 5 (`pairing_twice_reuses_the_stored_identity`).
- **A wrong PIN versus an unreachable host.** These must never be confused — one is worth retrying and the other is not. The handshake only catches a wrong PIN at step 4, *after* the host's signature checks out, which is also what stops "wrong PIN" being reported for a host that is not what it claimed. Pinned in Task 1 (`a_wrong_pin_is_its_own_error`) and Task 4.
- **The blocking call and the PIN.** Sunshine refuses a PIN nobody is waiting on, so the request has to be in flight before the PIN can be entered — but the PIN has to be on screen before the request is made. Getting this backwards gives a pairing that always times out. Pinned in Task 4's ordering and Task 6's live check.
- **The `uniqueid` changing between calls.** A pairing filed under one id and probed under another reads as not paired, which looks exactly like a pairing that failed. Pinned in Task 2 (`the_unique_id_is_stable_across_reads`).
- **A reply shape core renames.** Swift decoding `nil` instead of failing is the seam most likely to rot silently. Pinned in Task 3.

---

### Task 1: Carry `WrongPin` across the ABI

**Files:**
- Modify: `src-tauri/ffi/src/lib.rs`
- Test: same file's tests module

**Interfaces:**
- Produces: a `Reply` that can carry a machine-readable failure kind alongside the human-readable error. Shape: `{"ok":false,"error":"…","kind":"wrongPin"}`, with `kind` absent for every failure that is not one of a known set.

The error string is for showing; `kind` is for branching. Collapsing `WrongPin` into prose would make Swift match on English, which breaks the moment the wording improves.

- [ ] **Step 1: Write the failing test.**

```rust
#[test]
fn a_wrong_pin_is_its_own_error() {
    // A reply carrying a kind keeps it alongside the words.
    let json = serde_json::to_string(&Reply::<()>::failed(
        "That PIN did not match. Try pairing again.",
        Some("wrongPin"),
    ))
    .unwrap();
    let v: Value = serde_json::from_str(&json).unwrap();
    assert_eq!(v["ok"], false);
    assert_eq!(v["kind"], "wrongPin");
    assert!(v["error"].as_str().unwrap().contains("PIN"));
}

#[test]
fn an_ordinary_failure_carries_no_kind() {
    let json = serde_json::to_string(&Reply::<()>::err("the host is unreachable")).unwrap();
    let v: Value = serde_json::from_str(&json).unwrap();
    assert!(v.get("kind").is_none(), "kind must be absent, not null");
}
```

- [ ] **Step 2: Run them to verify they fail.** `cd src-tauri && cargo test -p dusk-ffi a_wrong_pin`. Expected: no `failed` constructor.
- [ ] **Step 3: Implement.** Add `kind: Option<&'static str>` to `Reply`, `skip_serializing_if = "Option::is_none"`, and a `failed(error, kind)` constructor. Leave `err` as it is so no existing call site changes.
- [ ] **Step 4: Verify.** Backend checks.
- [ ] **Step 5: Commit.** "Let a reply say which failure it is, not only what went wrong"

---

### Task 2: An identity and a unique id, minted together

**Files:**
- Modify: `ios/DuskKit/Sources/DuskKit/Dusk.swift` (`Identity` gains `uniqueID`)
- Modify: `ios/DuskKit/Sources/DuskKit/IdentityStore.swift`
- Modify: `src-tauri/ffi/src/lib.rs` (`dusk_identity_generate` returns a unique id too)
- Modify: `src-tauri/ffi/include/dusk.h`, and copy to `ios/DuskKit/Sources/CDuskFFI/include/dusk.h`
- Test: `ios/DuskKit/Tests/DuskKitTests/StoreAndRegistryTests.swift`, `src-tauri/ffi/src/lib.rs` tests

**Interfaces:**
- Produces: `IdentityOut` gains `uniqueId: String` — 16 hex characters from `getrandom`, which is what Sunshine files the pairing under. `Identity` gains `public let uniqueID: String`.

Minted here rather than in Swift because it has to be minted *with* the certificate: an identity without its id cannot pair, and an id without its certificate pairs as a client that cannot connect.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test("An identity is minted once and then read")
func anIdentityIsMintedOnceAndThenRead() async throws {
    let store = EphemeralIdentityStore()
    let dusk = Dusk()
    let first = try await store.loadOrCreate(using: dusk, commonName: "t")
    let second = try await store.loadOrCreate(using: dusk, commonName: "t")
    #expect(first == second)
    #expect(first.uniqueID == second.uniqueID)
}

@Test("The unique id is stable across reads")
func theUniqueIdIsStableAcrossReads() throws {
    let store = KeychainIdentityStore(service: "dev.dusk.app.test", account: "uid")
    let identity = Identity(certPem: "c", keyPem: "k", uniqueID: "A1B2C3D4E5F60718")
    do {
        try store.clear()
        try store.save(identity)
        #expect(try store.load()?.uniqueID == "A1B2C3D4E5F60718")
        try store.clear()
    } catch IdentityStoreError.keychain(let status) {
        print("skipping: no keychain reachable (OSStatus \(status))")
    }
}
```

- [ ] **Step 2: Run them to verify they fail.** `cd ios/DuskKit && swift test --filter Identity`. Expected: `Identity` has no `uniqueID`.
- [ ] **Step 3: Implement.** 16 random bytes through `dusk_core::hex::hex`, uppercased — Sunshine's own ids are uppercase hex and a host's list is easier to read when they match.
- [ ] **Step 4: Verify.** Backend checks, Swift checks, and rebuild the dylib (`cargo build -p dusk-ffi --release`) before `swift test`, or the Swift side links a stale library and the new field decodes as missing.
- [ ] **Step 5: Commit.** "Mint the id a host files a pairing under beside the certificate"

---

### Task 3: `dusk_pair` on the ABI

**Files:**
- Modify: `src-tauri/ffi/src/lib.rs`
- Modify: `src-tauri/ffi/include/dusk.h`, copied to `ios/DuskKit/Sources/CDuskFFI/include/dusk.h`
- Test: `src-tauri/ffi/src/lib.rs` tests module

**Interfaces:**
- Produces:

```c
char *dusk_pair(const char *address, uint16_t http_port, uint16_t https_port,
                const char *cert_pem, const char *key_pem,
                const char *unique_id, const char *device_name,
                const char *pin);
```

Returns `{"ok":true,"value":{"serverCertPem":"…"}}`. Blocks for as long as the person takes to type the PIN.

The hash the host wants is **not** an argument. The implementation probes `serverinfo` on the plain port and derives it with `HashAlgo::for_app_version`, because a caller cannot reasonably know and a wrong choice fails at the first comparison with nothing useful to say.

- [ ] **Step 1: Write the failing tests.**

```rust
#[test]
fn pairing_refuses_arguments_it_cannot_use() {
    let s = CString::new("x").unwrap();
    assert!(unsafe {
        dusk_pair(std::ptr::null(), 47989, 47984, s.as_ptr(), s.as_ptr(),
                  s.as_ptr(), s.as_ptr(), s.as_ptr())
    }
    .is_null());
}

#[test]
fn pairing_an_unreachable_host_is_a_described_failure() {
    let addr = CString::new("127.0.0.1").unwrap();
    let s = CString::new("x").unwrap();
    let pin = CString::new("4821").unwrap();
    // Port 1: nothing listens, so this cannot reach the PIN step at all.
    let v = taken(unsafe {
        dusk_pair(addr.as_ptr(), 1, 1, s.as_ptr(), s.as_ptr(),
                  s.as_ptr(), s.as_ptr(), pin.as_ptr())
    });
    assert_eq!(v["ok"], false);
    assert!(v.get("kind").is_none(), "unreachable is not a wrong PIN");
    assert!(!v["error"].as_str().unwrap().is_empty());
}
```

- [ ] **Step 2: Run them to verify they fail.** `cd src-tauri && cargo test -p dusk-ffi pairing_`. Expected: no `dusk_pair`.
- [ ] **Step 3: Implement.** Borrow every string, refuse null; probe `serverinfo`; build `HostAddress` and `ClientInfo`; call `pairing::pair`; map `PairError::WrongPin` to `kind: "wrongPin"` and everything else to a plain error.
- [ ] **Step 4: Verify.** Backend checks, and `cargo clippy -p dusk-ffi --target aarch64-apple-ios` so the iOS slice is known clean.
- [ ] **Step 5: Commit.** "Pair with a host across the C ABI"

---

### Task 4: `Dusk.pair` in Swift, with the PIN in the caller's hands

**Files:**
- Create: `ios/DuskKit/Sources/DuskKit/Pairing.swift`
- Modify: `ios/DuskKit/Sources/DuskKit/Dusk.swift` (a `DuskError` case for a wrong PIN)
- Test: `ios/DuskKit/Tests/DuskKitTests/PairingTests.swift`

**Interfaces:**
- Produces: `PairingPin` — a four-digit PIN, generated with `SystemRandomNumberGenerator`, zero-padded, exposed as a `String` so `"0042"` stays four characters.
- Produces: `Dusk.pair(with:pin:as:name:) async throws -> PairedHost`, where `PairedHost` carries the host's certificate PEM.
- Produces: `DuskError.wrongPin`, decoded from `kind`.

The PIN is a parameter, not something `pair` invents, because the UI has to show it *before* the call is made. A `pair` that generated its own would have to hand it back through a callback, and there is no callback in this ABI.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test("A PIN is four digits, and keeps its leading zeros")
func aPinIsFourDigits() {
    for _ in 0..<200 {
        let pin = PairingPin.generate()
        #expect(pin.digits.count == 4)
        #expect(pin.digits.allSatisfy(\.isNumber))
    }
    #expect(PairingPin(value: 42).digits == "0042")
}

@Test("A wrong PIN is distinguishable from everything else")
func aWrongPinIsItsOwnError() async throws {
    // Nothing listens on port 1, so this is unreachable and must NOT
    // surface as a wrong PIN — the one it would be wrong to retry.
    do {
        _ = try await Dusk().pair(
            with: Host.Address(address: "127.0.0.1", httpPort: 1, httpsPort: 1),
            pin: PairingPin(value: 4821),
            as: Identity(certPem: "c", keyPem: "k", uniqueID: "A1"),
            name: "test")
        Issue.record("pairing a dead port should not succeed")
    } catch DuskError.wrongPin {
        Issue.record("unreachable was reported as a wrong PIN")
    } catch DuskError.failed {
        // Correct.
    }
}
```

- [ ] **Step 2: Run them to verify they fail.** `cd ios/DuskKit && swift test --filter Pairing`.
- [ ] **Step 3: Implement.** Decode `kind` in `Dusk.decode` and throw `.wrongPin` for `"wrongPin"`, otherwise `.failed`.
- [ ] **Step 4: Verify.** Swift checks, including the iOS triple.
- [ ] **Step 5: Commit.** "Pair from Swift, with the PIN shown before the call"

---

### Task 5: Remember the hosts this device paired with

**Files:**
- Create: `ios/DuskKit/Sources/DuskKit/PairedHosts.swift`
- Modify: `ios/DuskKit/Sources/DuskKit/HostRegistry.swift` (a card knows it has been paired before the first TLS probe answers)
- Test: `ios/DuskKit/Tests/DuskKitTests/PairingTests.swift`

**Interfaces:**
- Produces: `PairedHosts`, keyed by Sunshine's `uniqueid`, storing the host's certificate PEM and the name it gave. Backed by a file in Application Support, not the Keychain: a host certificate is not a secret, and the one secret here is already in the Keychain.

Worth keeping because a TLS probe takes a round trip, and a grid that shows every machine as unpaired for the first second of every launch reads as broken.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test("A paired host is remembered by Sunshine's id, not its address")
func pairedHostsAreKeyedById() throws {
    let hosts = PairedHosts(store: .ephemeral)
    try hosts.remember(uniqueID: "TOWER", certPem: "cert", name: "tower")
    #expect(try hosts.isPaired("TOWER"))
    #expect(try !hosts.isPaired("OTHER"))
}

@Test("Pairing twice reuses the stored identity")
func pairingTwiceReusesTheStoredIdentity() async throws {
    // The failure this guards: a second pairing attempt mints a second
    // identity, the host files it as a different client, and the first
    // pairing is dead with nothing said.
    let store = EphemeralIdentityStore()
    let dusk = Dusk()
    let a = try await store.loadOrCreate(using: dusk, commonName: "t")
    let b = try await store.loadOrCreate(using: dusk, commonName: "t")
    #expect(a.uniqueID == b.uniqueID)
    #expect(a.certPem == b.certPem)
}
```

- [ ] **Step 2: Run them to verify they fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Verify.** Swift checks.
- [ ] **Step 5: Commit.** "Remember which machines this device has paired with"

---

### Task 6: Pair with a real host, from the bridge

**Files:**
- Modify: `ios/DuskKit/Tests/DuskKitTests/PairingTests.swift` (a gated live test)
- Modify: `ios/README.md` (how to run it)

A pairing that has not been confirmed by the host has not happened. `paired=1` on the last step is the host's claim; the check is a TLS probe afterwards.

- [ ] **Step 1: Write the live test,** gated on `DUSK_PAIR_HOST` and skipped when unset, as `DUSK_TEST_HOST` already is. It mints an identity, prints the PIN, pairs, then probes over TLS and expects `.paired`.
- [ ] **Step 2: Run it against a real host.** `DUSK_PAIR_HOST=<addr> swift test --filter realHost`. Enter the PIN on the host when it prints. Expected: the probe comes back `.paired`.
- [ ] **Step 3: Run it a second time** with the same stored identity, and confirm it does not mint again and the host does not gain a second client.
- [ ] **Step 4: Check the wrong-PIN path by hand** — enter the wrong digits once and confirm `DuskError.wrongPin`, not a timeout or a generic failure.
- [ ] **Step 5: Tidy up.** Remove the test client from the host's paired list, and say so in the PR description so nobody inherits it.
- [ ] **Step 6: Commit.** "Pair with a real host from the bridge"

---

### Task 7: Docs

**Files:**
- Modify: `docs/ios.md` (move pairing from "what is left" to "where it stands")
- Modify: `ios/README.md` (what an iOS client can do today)
- Modify: `docs/superpowers/specs/2026-12-18-ios-client-design.md` (status line)

- [ ] **Step 1: Write the docs above.** Record anything that bit, with the measurement rather than the lesson — that section of `docs/ios.md` has earned its keep.
- [ ] **Step 2: Verify.** Backend checks, Swift checks, `npm run typecheck`, and CI green on all three OSes.
- [ ] **Step 3: Commit.** "Record that a phone can pair"
