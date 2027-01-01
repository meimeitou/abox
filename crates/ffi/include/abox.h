#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
uint32_t abox_abi_version(void);
typedef struct AboxLan AboxLan;
AboxLan *abox_start(const char *directory, bool internet);
AboxLan *abox_start_private_v1(const char *directory, const char *host, bool relay_only);
/* Application-private LAN path. -1 inspect, 0 purge partials, 1..365 retention days. */
char *abox_storage(const char *directory, int32_t days);
char *abox_lan_state(const AboxLan *handle);
/* Local direct configuration and pairing JSON. Submission is asynchronous. */
bool abox_lan_direct(const AboxLan *handle, const char *json);
bool abox_lan_ticket(const AboxLan *handle, const char *id);
bool abox_lan_invite(const AboxLan *handle, const char *id);
bool abox_lan_trust(const AboxLan *handle, const char *id, bool enabled);
bool abox_send_file(const AboxLan *handle, const char *id, const char *token, const char *name);
/* Borrow a private queue item (batch UUID / item token). The queue retains ownership. */
bool abox_send_queued_file(const AboxLan *handle, const char *id, const char *token, const char *name, const char *key);
bool abox_respond_mode(const AboxLan *handle, const char *id, uint8_t mode);
void abox_network_changed(const AboxLan *handle);
void abox_clip_listen(const AboxLan *handle, void (*wake)(void));
/* 0 accepted, 1 busy, 2 invalid, 3 duplicate, 4 closed */
uint8_t abox_request_submit(const AboxLan *handle, const uint8_t *json, size_t len);
bool abox_clip_command(const AboxLan *handle, const uint8_t *json, size_t len);
char *abox_clip_next(const AboxLan *handle);
/* Default agent feature. Use a chat handle for model-only requests and an
   existing LAN handle for peer tools. Release states with abox_string_free. */
typedef struct AboxChat AboxChat;
AboxChat *abox_chat_open(void);
void abox_chat_close(AboxChat *handle);
bool abox_chat_command(const AboxChat *handle, const uint8_t *json, size_t len);
char *abox_chat_state(const AboxChat *handle);
bool abox_agent_command(const AboxLan *handle, const uint8_t *json, size_t len);
char *abox_agent_state(const AboxLan *handle);
void abox_string_free(char *state);
void abox_lan_stop(AboxLan *handle);
#ifdef __cplusplus
}
#endif
