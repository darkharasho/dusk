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
 * Mint a client identity: {"certPem":"...","keyPem":"..."}.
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

#ifdef __cplusplus
}
#endif

#endif /* DUSK_H */
