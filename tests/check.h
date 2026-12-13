#pragma once
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    std::cerr << __FILE__ << ':' << __LINE__ << ": " << #__VA_ARGS__ << '\n'; \
    std::exit(EXIT_FAILURE); } } while (false)
template<class F> void rejects(F&& function) {
    bool caught = false;
    try { function(); } catch (const std::exception&) { caught = true; }
    CHECK(caught);
}
