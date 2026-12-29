#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
typedef struct HXLink HXLink;
HXLink *hx_open(const uint8_t *data, size_t count);
bool hx_send(HXLink *link, const uint8_t *data, size_t count);
ptrdiff_t hx_poll(HXLink *link, uint8_t **frame);
void hx_free(uint8_t *frame, size_t count);
void hx_close(HXLink *link);
