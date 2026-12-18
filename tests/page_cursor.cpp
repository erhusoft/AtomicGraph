#include "pages/pool.h"
#include "tests/check.h"
#include <bit>
#include <random>
#include <vector>
namespace {
/// Literal step-by-step search, kept as the reference the fast search must match.
struct Reference {
    std::vector<std::uint64_t> words;
    std::uint32_t used = 0, cursor = 0;
    std::uint32_t take() {
        const auto count = static_cast<std::uint32_t>(words.size());
        std::uint64_t index = std::uint64_t(count) * 64;
        if (used + 1 <= std::uint64_t(count) * 64) {
            for (std::uint32_t step = 0; step < count; ++step) {
                auto word = cursor + step;
                if (word >= count) word -= count;
                if (words[word] == ~std::uint64_t(0)) continue;
                index = std::uint64_t(word) * 64 + std::countr_zero(~words[word]);
                cursor = word;
            }
        }
        if (index / 64 == words.size()) words.push_back(0);
        words[index / 64] |= std::uint64_t(1) << (index % 64);
        ++used;
        return static_cast<std::uint32_t>(index + 1);
    }
    void give(std::uint32_t page) {
        words[(page - 1) / 64] &= ~(std::uint64_t(1) << ((page - 1) % 64));
        --used;
    }
};
}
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
    // The fast search matches the literal one over long random runs, from dense maps to nearly empty ones.
    for (unsigned seed = 1; seed <= 60; ++seed) {
        std::mt19937 random(seed);
        PageBitmap pages;
        Reference reference;
        std::vector<std::uint32_t> held;
        const unsigned limit = 100 + seed * 300;
        const unsigned growth = seed % 3 == 0 ? 50 : 55;
        for (int i = 0; i < 30000; ++i) {
            // Every few thousand steps, drain almost everything to leave a large, sparse map.
            bool drain = i % 5000 > 4000;
            bool grow = held.empty() || (!drain && held.size() < limit && random() % 100 < growth);
            if (grow) {
                auto page = pages.take();
                CHECK(page == reference.take());
                CHECK(pages.cursor() == reference.cursor);
                held.push_back(page);
            } else {
                auto at = random() % held.size();
                pages.give(held[at]);
                reference.give(held[at]);
                held[at] = held.back();
                held.pop_back();
            }
        }
    }
}
