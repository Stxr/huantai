#include "pet_idle.h"
#include "pet_preferences.h"

bool pet_idle_poll(pet_idle_t *state, unsigned option, uint64_t now_ms)
{
    uint32_t timeout=pet_standby_timeout_ms(option);
    if (!state || state->asleep || state->consuming_wake || !timeout || now_ms<state->last_activity_ms || now_ms-state->last_activity_ms<timeout) return false;
    state->asleep=true;
    return true;
}

bool pet_idle_input(pet_idle_t *state, unsigned button, unsigned event, uint64_t now_ms)
{
    if (!state || button>2 || event>3) return false;
    state->last_activity_ms=now_ms;
    if (state->asleep) {
        state->asleep=false;
        state->wake_button=button;
        state->consuming_wake=event==0;
        return false;
    }
    if (state->consuming_wake) {
        if (button==state->wake_button && event!=0) state->consuming_wake=false;
        return false;
    }
    return event!=0;
}
