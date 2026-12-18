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
 * Probe a host over TLS (47984) with an identity presented.
 *
 * The only way to learn whether this client is paired: the host answers
 * PairStatus against the certificate it is talking to.
 */
char *dusk_probe_host_tls(const char *address, uint16_t port,
                          const char *cert_pem, const char *key_pem);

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

#ifdef __cplusplus
}
#endif

#endif /* DUSK_H */
