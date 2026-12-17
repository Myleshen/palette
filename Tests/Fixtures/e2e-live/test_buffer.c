/* Palette e2e live harness: every syntax group the palette must paint. */
#include <stdio.h>

typedef struct PaletteSample {
    const char *label;
    int count;
} PaletteSample;

static int palette_add(int left, int right) {
    int total = left + right;
    if (total > 0) {
        return total * 42;
    }
    return 0;
}

int main(void) {
    const char *message = "palette live syntax string";
    int value = palette_add(3, 4);
    printf("%s = %d\n", message, value);
    return 0;
}
