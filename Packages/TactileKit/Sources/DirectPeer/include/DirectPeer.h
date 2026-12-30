#pragma once
#include <mach/message.h>
#include <sys/types.h>

// Returns zero if either endpoint's audit session cannot be established.
pid_t TDPeer(int descriptor, audit_token_t *token);
int TDOpen(const char *path, int serving);
int TDAccept(int listener);
void TDUnlink(const char *path, int listener);
