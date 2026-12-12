#pragma once
#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace rv {
using Word = std::uint32_t;
using Image = std::vector<Word>;
Image read_image(const std::string &path, unsigned capacity);
std::string hex(Word value, unsigned width = 8);
struct Event {
    Word pc = 0, instr = 0, next = 0, value = 0, addr = 0, data = 0;
    unsigned rd = 0, size = 0, cause = 0;
    bool load = false;
    std::string stop;
};
class Model {
  public:
    Model(Image program, const Image &data);
    void reset();
    Event step();
    Word pc = 0;
    unsigned long long count = 0;
    std::array<Word, 32> regs{};
    std::array<unsigned char, 16384> ram{};

  private:
    Image rom;
};
} // namespace rv
