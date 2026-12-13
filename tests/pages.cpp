#include "pages/zone.h"
#include "tests/check.h"
// Adapted from EdgeVectorPageTests and CacheAndSidePageReservationTests.
int main() {
    using atg::Zone;
    std::uint32_t first;
    {
        Zone zone;
        auto a = zone.allocate(160, 8);
        first = a.page;
        CHECK(a.start == 24);
        CHECK(zone.allocate(160, 8).start == 184);
        auto side = zone.allocate(280, 8);
        CHECK(side.page == first + 1 && side.start == 24);
        auto type = zone.allocate(40, 8);
        CHECK(type.page == first + 2 && type.start == 24);
        CHECK(zone.allocate(28, 4).start == 64);
    }
    Zone z;
    CHECK(z.allocate(8, 8).page == first);
    auto block = z.allocate(10, 1, true);
    auto page = block.page;
    z.reallocate(block, 20, 1);
    CHECK(block.page == page && block.start == 32 && block.size == 20);
    z.allocate(28, 4);
    z.reallocate(block, 40, 1);
    CHECK(block.start == 80);
    auto recycled = z.allocate(20, 4, true);
    CHECK(recycled.start == 32);
    z.give({page, 200, 12});
    auto wrongSize = z.allocate(8, 4, true);
    CHECK(wrongSize.start != 200);
    CHECK(z.allocate(12, 8, true).start == 200);
    z.give({page, 301, 10}); // Round to 304, leaving 7: rejected.
    CHECK(z.allocate(7, 4, true).start != 304);
    z.give({page, 320, 8});
    z.give({page, 336, 8});
    CHECK(z.allocate(8, 16, true).start == 336);
    CHECK(z.allocate(8, 16, true).start == 320);
    Zone empty;
    CHECK(empty.allocate(280, 8).start == 24);
    CHECK(empty.allocate(40, 8).start == 304);
    Zone huge;
    CHECK(huge.allocate(1024, 16).start == 32);
    CHECK(huge.pageCount() == 3);
    CHECK(huge.allocate(8, 8).start == 24);
    rejects([&] { z.allocate(4, 3); });
}
