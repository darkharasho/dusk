/*
 * dusk-ffi — a C ABI over dusk-core.
 *
 * Hand-written rather than generated: the surface is small enough that a
 * generator would be more to keep working than the header itself, and this
 * way the comments can say what the contract is.
 *
 * Every function returning char* returns a NUL-terminated UTF-8 JSON
 * document the caller MUST release with dusk_string_free. A NULL return
 * means the arguments were unusable (NULL or non-UTF-8) and is the only
 * failure not reported as JSON.
 *
 * Replies are {"ok":true,"value":...} or {"ok":false,"error":"..."}.
 *
 * Every call BLOCKS. Call them off your main thread.
 */

#ifndef DUSK_H
#define DUSK_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Release a string this library handed out. NULL is allowed. */
void dusk_string_free(char *ptr);

/* Which Dusk this is. A smoke test for the whole bridge. */
char *dusk_version(void);

/*
 * Mint a client identity: {"certPem":"...","keyPem":"...","uniqueId":"..."}.
 *
 * uniqueId is the id a host files the pairing under — Sunshine keys its
 * paired-client list on it, so every later request about that pairing must
 * carry the same one. It is minted here with the certificate because one is
 * useless without the other.
 *
 * Keep both halves — the Keychain is the right place on Apple platforms —
 * and pass them back to every call that needs them. Minting twice means
 * pairing twice, so mint once and store the result.
 */
char *dusk_identity_generate(const char *common_name);

/*
 * Probe a host over the plain GameStream port (47989).
 *
 * Says whether it is up and whether it is busy. CANNOT tell paired from
 * unpaired — Sunshine answers PairStatus as 0 to everyone over plain HTTP —
 * so "pairing" comes back "unknown".
 */
char *dusk_probe_host(const char *address, uint16_t port);

/*
 * Probe a host over TLS (47984) with an identity presented, falling back to
 * the plain port for what an unpaired host will not say.
 *
 * The TLS probe is the only way to learn whether this client is paired: the
 * host answers PairStatus against the certificate it is talking to. But an
 * UNPAIRED host answers only `<root status_code="401"/>` — no uniqueid, no
 * hostname, no state — so plain_port is asked as well and the two answers
 * are merged: the TLS probe's verdict on pairing, everything else from
 * whichever said it. Pass 0 for plain_port to ask only over TLS.
 *
 * Without this a machine that has not paired has no uniqueid, which means
 * two addresses for it cannot be folded onto one card and it cannot be
 * paired with automatically — the id is what the request is signed for.
 */
char *dusk_probe_host_tls(const char *address, uint16_t port,
                          uint16_t plain_port, const char *cert_pem,
                          const char *key_pem);

/*
 * Pair with a host, using a PIN the person types on that host:
 * {"serverCertPem":"..."}.
 *
 * BLOCKS for as long as they take. Sunshine refuses a PIN nobody is waiting
 * on, so this begins the exchange and then waits — the PIN has to be on
 * screen BEFORE this is called, not after it returns.
 *
 * A wrong PIN comes back as {"ok":false,"kind":"wrongPin",...}, which is the
 * one failure worth offering a retry for. Everything else, a host that
 * cannot be reached included, carries no kind.
 *
 * The hash the host wants is not an argument: this probes serverinfo and
 * works it out, because a caller cannot reasonably know.
 */
char *dusk_pair(const char *address, uint16_t http_port, uint16_t https_port,
                const char *cert_pem, const char *key_pem,
                const char *unique_id, const char *device_name,
                const char *pin);

/*
 * What size a host will stream at, for a client of a given screen:
 * {"width":..,"height":..,"displays":..,"os":".."}.
 *
 * For remote desktop rather than gaming this is the important one: a host
 * streaming a virtual display answers with the size closest to the asker's
 * own screen that the display can do, so the stream arrives the shape of the
 * device instead of letterboxed into it. Pass REAL PIXELS — on Apple
 * hardware that is UIScreen.nativeBounds, not bounds.
 *
 * 0 for width and height means "tell it nothing" and gets the host default.
 *
 * Asks the Dusk on the host, not Sunshine. A host without Dusk cannot
 * answer, and that comes back as an error.
 */
char *dusk_host_screen(const char *address, uint32_t width, uint32_t height);

/*
 * ----------------------------------------------------------------- stream
 *
 * Starting a session on a host, and ending one. For a client that decodes
 * the stream itself; the desktop drives a separate client process instead
 * and needs none of this.
 *
 * Both take ONE JSON document rather than a dozen C parameters, because a
 * positional signature that long is one every caller gets wrong once:
 *
 *   {
 *     "address": "192.168.1.50",     // required
 *     "httpsPort": 47984,
 *     "certPem": "-----BEGIN ...",   // required: this device's identity
 *     "keyPem":  "-----BEGIN ...",   // required
 *     "uniqueId": "0123456789ABCDEF",// required: the id the host filed the
 *                                    //   pairing under
 *     "serverCertPem": "-----BEGIN ...", // the host's, from pairing. With
 *                                    //   none, any certificate is accepted
 *                                    //   — so pass it.
 *     "appId": "",                   // "" means the desktop, looked up in
 *                                    //   the host's own app list
 *     "width": 2388, "height": 1668, "fps": 60,
 *     "sops": false,                 // let the host retune the app
 *     "playAudioOnHost": false,
 *     "audioConfiguration": 13258242,// stereo
 *     "extraQuery": "&corever=1"     // LiGetLaunchUrlQueryParameters()
 *   }
 */

/*
 * Start — or rejoin — a session:
 * {"resumed":false,"rtspSessionUrl":"rtsp://..","appVersion":"7.1.431.-1",
 *  "gfeVersion":null,"serverCodecModeSupport":0,"riKey":"<hex>",
 *  "riKeyId":123,"width":..,"height":..,"fps":..,"audioConfiguration":..}
 *
 * BLOCKS while the host starts the app, which on a machine that has to
 * switch display modes first is seconds.
 *
 * "resumed" true means the host was already streaming and this rejoined that
 * session rather than starting a new one — which is what makes coming back
 * to a stream after the app was backgrounded work.
 *
 * "riKey" IS A SECRET. It is this session's input key: hand it to
 * LiStartConnection and nothing else, and never log it.
 *
 * {"ok":false,"kind":"notPaired"} means the host no longer recognises this
 * device. That needs pairing, not a retry.
 */
char *dusk_stream_begin(const char *request_json);

/*
 * Tell the host the session is over. Takes the same document.
 *
 * Best effort: a host that cannot be reached to be told has still lost its
 * client. What it buys is the host closing the session down now instead of
 * waiting for the stream to time out — the difference between a machine
 * that can be streamed to again at once and one that reads as busy for the
 * next half minute.
 */
char *dusk_stream_cancel(const char *request_json);

/*
 * ---------------------------------------------------------------- account
 *
 * Signing in with GitHub, so this device and the owner's own machines pair
 * with no PIN and nothing on anyone's screen.
 *
 * THE CALLER OWNS THE KEYSTORE. Every call below takes the stored sign-in as
 * a JSON string ("stored", NULL when there is none) and hands back a new one
 * whenever it changed. That blob holds the GitHub token and this device's
 * two private keys: it belongs in the Keychain, this-device-only, and
 * nowhere else — not UserDefaults, not a log, not anything above the native
 * layer.
 *
 * A "stored" that cannot be parsed is reported as a failure, never as a
 * device with no sign-in. The difference matters: minting a replacement
 * identity over one that was merely unreadable orphans this device's entry
 * on the account and loses every sealed message addressed to it.
 */

/* Whether this build has a GitHub client ID: {"available":true}. With none,
 * say sign-in is unavailable in this build rather than failing obscurely. */
char *dusk_account_available(void);

/* Start the device flow:
 * {"deviceCode":"..","userCode":"..","verificationUrl":"..",
 *  "expiresIn":900,"interval":5}.
 * Show userCode and verificationUrl; keep deviceCode for the polls. */
char *dusk_account_begin(void);

/* Ask ONCE whether the code has been entered: {"status":"pending"} ,
 * {"status":"slowDown"} or {"status":"token","token":{...}}.
 *
 * One poll, not a loop — the waiting belongs to whoever has the screen and
 * the Cancel button. Leave "interval" seconds between polls and add five
 * more each time it answers slowDown; that is GitHub's rule.
 *
 * "token" is a secret. Hand it straight to dusk_account_finish. */
char *dusk_account_poll(const char *device_code);

/* Finish signing in and publish this device to the account:
 * {"stored":"...","user":{"id":..,"login":"..","avatarUrl":".."}}.
 *
 * Keep "stored" in the Keychain, replacing whatever was there. Passing the
 * existing blob matters: signing in again as the same person keeps this
 * device's machine id, so its entry on the account is replaced rather than
 * joined by a stale one. */
char *dusk_account_finish(const char *stored, const char *token,
                          const char *device_name);

/* The account's machine list:
 * {"user":{..},"machine":"..","machines":[{"id":"..","name":"..",
 *  "addresses":[..],"client":false,"thisMachine":true}],"expired":".."}.
 *
 * GOES TO GITHUB EVERY TIME — there is no cache between calls. For a launch,
 * a sign-in, and a timer measured in minutes. On a grid's poll tick it would
 * spend the account's whole rate limit.
 *
 * Signed out is {"user":null,"machines":[]} and not a failure. */
char *dusk_account_machines(const char *stored);

/* Sign out: take this device off the account's list so the others stop
 * trusting it. Best effort against GitHub — a device signing out with no
 * network still signs out — so clear the keystore whatever this answers. */
char *dusk_account_sign_out(const char *stored);

/* Pair with a host by certificate, no PIN:
 * {"serverCertPem":"..","uniqueId":"..","ready":true}.
 *
 * This device sends its certificate signed for that host; the host checks
 * the signature against the account's machine list and replies with its own,
 * signed back. Both halves are checked here.
 *
 * {"ok":false,"kind":"usePin"} means nothing went wrong and the PIN is the
 * way in: a host that is not one of yours, one too old to know the request,
 * or one that declined. Fall back; do not retry it on a timer.
 *
 * "ready" false means the host recorded the pairing and has to wait for a
 * stream to end before it can stream here. A probe will report it paired. */
char *dusk_account_pair_cert(const char *stored, const char *address,
                             const char *host_unique_id, const char *cert_pem,
                             const char *device_name);

/*
 * Pair with one of YOUR OWN machines by handing its Dusk a PIN:
 * {"serverCertPem":".."}.
 *
 * The fallback for a host on your account that will not pair by
 * certificate — one that cannot read its own certificate, say. This makes
 * up a PIN, begins the ordinary pairing with it, and asks the host's Dusk to
 * enter that PIN itself, signed, so nobody is shown anything. The PIN is
 * never returned and never logged.
 *
 * ONLY for a machine on your own account. It is the signature that makes the
 * host enter the PIN without asking a person; try it on a stranger's machine
 * and you put a prompt in front of whoever is sitting there.
 *
 * A host whose Dusk does not answer comes back as an error at once rather
 * than holding a pairing open: nobody here is being shown a PIN to type.
 *
 * device_name is what the host files the pairing under and shows to whoever
 * it asks. It has to be passed: every iPhone calls itself "localhost", so a
 * host that took the asker's own hostname filed the phone as that.
 */
char *dusk_account_pair_pin(const char *stored, const char *address,
                            uint16_t http_port, uint16_t https_port,
                            const char *cert_pem, const char *key_pem,
                            const char *unique_id, const char *device_name);

/* Which machine is this? {"machine":"..","name":"..","version":".."}.
 *
 * The join between the account's list, which is keyed by machine id, and
 * whatever is advertising on this network. A name will not do it: a machine
 * can be one thing on the account and another over Bonjour.
 *
 * An error means nothing answered or a Dusk too old to know the question
 * did — which is "cannot be claimed as yours", not a fault. */
char *dusk_identify(const char *address);

#ifdef __cplusplus
}
#endif

#endif /* DUSK_H */
