#include "identity/id.h"
#include "tests/check.h"
// Adapted from IdentityTests and ReusedAttributeIdentityTests.
int main() {
    using atg::Id;
    static_assert(sizeof(Id) == 8);
    CHECK(!Id{});
    auto a = Id::make(0x12345678, 0xABCD, 0xFEDC);
    CHECK(a.index() == 0x12345678);
    CHECK(a.graph() == 0xABCD);
    CHECK(a.generation() == 0xFEDC);
    CHECK(Id::fromRaw(a.raw()) == a);
    CHECK(a != Id::make(a.index(), a.graph(), 1));
    CHECK(a != Id::make(a.index(), 1, a.generation()));
    rejects([] { Id::make(1, 0, 1); });
    rejects([] { Id::make(1, 1, 0); });
}
