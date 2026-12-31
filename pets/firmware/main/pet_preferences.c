#include "pet_preferences.h"
#include <string.h>

bool pet_preferences_decode(const void *data, size_t length, pet_preferences_t *preferences)
{
    if (!preferences) return false;
    *preferences=pet_preferences_defaults();
    if (!data || (length!=2 && length!=sizeof(*preferences))) return false;
    pet_preferences_t candidate=pet_preferences_defaults();
    memcpy(&candidate,data,length);
    if (!pet_preferences_valid(&candidate)) return false;
    *preferences=candidate; return true;
}

pet_preferences_t pet_preferences_defaults(void)
{
    return (pet_preferences_t){.brightness=PET_TIER_MEDIUM,.mic_threshold=PET_TIER_LOW,.standby=PET_STANDBY_30_MIN};
}
bool pet_preferences_valid(const pet_preferences_t *p)
{
    return p && p->brightness<PET_TIER_COUNT && p->mic_threshold<PET_TIER_COUNT && p->standby<PET_STANDBY_COUNT;
}
uint32_t pet_standby_timeout_ms(unsigned option)
{
    static const uint32_t timeouts[PET_STANDBY_COUNT]={300000,1800000,0};
    return timeouts[option<PET_STANDBY_COUNT ? option : PET_STANDBY_30_MIN];
}
uint8_t pet_brightness_percent(unsigned tier)
{
    static const uint8_t percent[PET_TIER_COUNT]={20,40,75};
    return percent[tier<PET_TIER_COUNT ? tier : PET_TIER_MEDIUM];
}
uint16_t pet_mic_threshold(unsigned tier, uint16_t floor)
{
    if (tier>=PET_TIER_COUNT) tier=PET_TIER_LOW;
    uint32_t threshold=(uint32_t)floor*(4+tier)/2+40+20*tier;
    uint32_t minimum=120+40*tier;
    if (threshold<minimum) threshold=minimum;
    return threshold>UINT16_MAX ? UINT16_MAX : (uint16_t)threshold;
}
