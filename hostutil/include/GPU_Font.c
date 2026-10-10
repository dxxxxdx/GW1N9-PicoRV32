#include "GPU_Font.h"

int GPU_Font_Write32(uint32_t byteOffset, uint32_t value)
{
    volatile uint32_t *target;

    if ((byteOffset & 3u) != 0u || byteOffset > GPU_FONT_BYTES - 4u)
        return 0;
    target = (volatile uint32_t *)(GPU_FONT_DATA_BASE + byteOffset);
    *target = value;
    return 1;
}

int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value)
{
    volatile const uint32_t *source;

    if (value == 0 || (byteOffset & 3u) != 0u ||
        byteOffset > GPU_FONT_BYTES - 4u)
        return 0;
    source = (volatile const uint32_t *)(GPU_FONT_DATA_BASE + byteOffset);
    *value = *source;
    return 1;
}

int GPU_Font_LoadWords(uint32_t byteOffset, const uint32_t *words,
                       uint32_t wordCount)
{
    uint32_t i;

    if (words == 0 || (byteOffset & 3u) != 0u ||
        wordCount > (GPU_FONT_BYTES - byteOffset) / 4u)
        return 0;
    for (i = 0u; i < wordCount; ++i)
        (void)GPU_Font_Write32(byteOffset + i * 4u, words[i]);
    return 1;
}
