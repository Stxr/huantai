#pragma once
#include <stdbool.h>
#include <stdint.h>
typedef struct {
    uint64_t last_activity_ms;
    bool asleep, consuming_wake;
    unsigned wake_button;
} pet_idle_t;
bool pet_idle_poll(pet_idle_t *state, unsigned option, uint64_t now_ms);
// PRESS=0, CLICK=1, DOUBLE=2, LONG=3. The waking gesture is consumed.
bool pet_idle_input(pet_idle_t *state, unsigned button, unsigned event, uint64_t now_ms);
