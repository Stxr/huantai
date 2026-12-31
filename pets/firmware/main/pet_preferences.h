#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

enum { PET_TIER_LOW, PET_TIER_MEDIUM, PET_TIER_HIGH, PET_TIER_COUNT };
enum { PET_STANDBY_5_MIN, PET_STANDBY_30_MIN, PET_STANDBY_NEVER, PET_STANDBY_COUNT };
typedef struct { uint8_t brightness, mic_threshold, standby; } pet_preferences_t;
pet_preferences_t pet_preferences_defaults(void);
bool pet_preferences_valid(const pet_preferences_t *preferences);
uint8_t pet_brightness_percent(unsigned tier);
uint16_t pet_mic_threshold(unsigned tier, uint16_t floor);
uint32_t pet_standby_timeout_ms(unsigned option);
bool pet_preferences_decode(const void *data, size_t length, pet_preferences_t *preferences);
