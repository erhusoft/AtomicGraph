#include <cstdlib>
int main() {
#if __cplusplus < 202002L
    return EXIT_FAILURE;
#endif
    return EXIT_SUCCESS;
}
