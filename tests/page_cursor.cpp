#include "pages/pool.h"
#include "tests/check.h"
// Page numbers follow the native cursor search, which can skip the lowest free page.
int main() {
    using atg::PageBitmap;
    {
        PageBitmap pages;
        for (std::uint32_t i = 1; i <= 64; ++i) CHECK(pages.take() == i);
        // A full word grows the map: the cursor stays on the word that last had room.
        CHECK(pages.take() == 65);
        CHECK(pages.take() == 66);
        CHECK(pages.cursor() == 1);
    }
    {
        PageBitmap pages;
        for (std::uint32_t i = 1; i <= 192; ++i) CHECK(pages.take() == i);
        CHECK(pages.cursor() == 2);
        pages.give(10);
        pages.give(140);
        // The search keeps going after a hit, from the word it hit: it ends on page 140, not on 10.
        CHECK(pages.take() == 140);
        CHECK(pages.cursor() == 2);
        CHECK(pages.take() == 10);
        CHECK(pages.cursor() == 0);
        // With no room left the map grows at its end.
        CHECK(pages.take() == 193);
    }
    {
        PageBitmap pages;
        for (std::uint32_t i = 1; i <= 256; ++i) CHECK(pages.take() == i);
        pages.give(5);
        pages.give(70);
        CHECK(pages.take() == 5);  // From cursor 3 the first word with room is word 0.
        CHECK(pages.cursor() == 0);
        CHECK(pages.take() == 70);
        CHECK(pages.cursor() == 1);
    }
    {
        PageBitmap pages;
        CHECK(pages.take() == 1);
        pages.give(1);
        CHECK(pages.take() == 1);
    }
}
