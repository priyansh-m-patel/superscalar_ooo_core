#include "iss_ref.h"
#include <fstream>
#include <iomanip>
#include <sstream>
#include <stdexcept>

namespace rv {
std::string hex(Word value, unsigned width) {
    std::ostringstream s;
    s << std::hex << std::setw(width) << std::setfill('0') << value;
    return s.str();
}
Image read_image(const std::string &path, unsigned capacity) {
    std::ifstream f(path);
    if (!f)
        throw std::runtime_error("cannot open " + path);
    Image words;
    std::string line;
    while (std::getline(f, line)) {
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        if (line.size() != 8 || line.find_first_not_of("0123456789abcdefABCDEF") != line.npos ||
            words.size() >= capacity)
            throw std::runtime_error("invalid image at " + path + ":" +
                                     std::to_string(words.size() + 1));
        words.push_back(static_cast<Word>(std::stoul(line, nullptr, 16)));
    }
    if (f.bad())
        throw std::runtime_error("image read failed");
    return words;
}
Model::Model(Image program, const Image &data) : rom(std::move(program)) {
    if (rom.size() > 1024 || data.size() > 4096)
        throw std::runtime_error("oversized image");
    for (unsigned i = 0; i < data.size(); ++i)
        for (unsigned b = 0; b < 4; ++b)
            ram[i * 4 + b] = static_cast<unsigned char>(data[i] >> (8 * b));
}
void Model::reset() {
    regs.fill(0);
    pc = 0;
    count = 0;
}
static Word sext(Word v, unsigned bits) {
    const Word sign = 1u << (bits - 1);
    return (v ^ sign) - sign;
}
static std::int64_t signed_value(Word v) {
    return v & 0x80000000u ? std::int64_t(v) - 0x100000000LL : v;
}
static Word asr(Word x, unsigned n) {
    return n && (x >> 31) ? (x >> n) | (~Word(0) << (32 - n)) : x >> n;
}
Event Model::step() {
    Event e;
    e.pc = pc;
    if ((pc & 3) || pc / 4 >= rom.size()) {
        e.stop = "FETCH_ERROR";
        return e;
    }
    const Word w = e.instr = rom[pc / 4];
    const unsigned op = w & 127, d = (w >> 7) & 31, f = (w >> 12) & 7, g = w >> 25;
    const Word a = regs[(w >> 15) & 31], b = regs[(w >> 20) & 31], imm = sext(w >> 20, 12);
    Word v = 0;
    bool writes = true, valid = true;
    e.next = pc + 4;
    switch (op) {
    case 0x37:
        v = w & 0xfffff000u;
        break;
    case 0x17:
        v = pc + (w & 0xfffff000u);
        break;
    case 0x6f:
        v = pc + 4;
        e.next =
            pc + sext(((w >> 31) << 20) | (w & 0xff000) | ((w >> 9) & 0x800) | ((w >> 20) & 0x7fe), 21);
        break;
    case 0x67:
        valid = f == 0;
        v = pc + 4;
        e.next = (a + imm) & ~1u;
        break;
    case 0x63: {
        writes = false;
        bool taken = false;
        switch (f) {
        case 0:
            taken = a == b;
            break;
        case 1:
            taken = a != b;
            break;
        case 4:
            taken = signed_value(a) < signed_value(b);
            break;
        case 5:
            taken = signed_value(a) >= signed_value(b);
            break;
        case 6:
            taken = a < b;
            break;
        case 7:
            taken = a >= b;
            break;
        default:
            valid = false;
        }
        if (taken)
            e.next = pc + sext(((w >> 31) << 12) | ((w << 4) & 0x800) | ((w >> 20) & 0x7e0) |
                                   ((w >> 7) & 0x1e),
                               13);
        break;
    }
    case 3:
    case 0x23: {
        e.load = op == 3;
        writes = e.load;
        valid = f <= 2 || (e.load && (f == 4 || f == 5));
        if (!valid)
            break;
        const unsigned size = 1u << (f & 3);
        e.addr = a + (e.load ? imm : sext((g << 5) | d, 12));
        if (e.addr & (size - 1)) {
            e.stop = "MISALIGNED";
            e.cause = e.load ? 4 : 6;
            return e;
        }
        Word index = e.addr & 16383;
        if (e.load) {
            for (unsigned i = 0; i < size; ++i)
                v |= Word(ram[index + i]) << (8 * i);
            if (f < 2)
                v = sext(v, 8 * size);
        } else {
            e.size = size;
            e.data = b & (~Word(0) >> (32 - 8 * size));
            for (unsigned i = 0; i < size; ++i)
                ram[index + i] = static_cast<unsigned char>(b >> (8 * i));
        }
        break;
    }
    case 0x13:
    case 0x33: {
        const bool reg = op == 0x33;
        const Word y = reg ? b : imm;
        if (reg && g == 1) {
            std::uint64_t product;
            if (f == 1)
                product = signed_value(a) * signed_value(b);
            else if (f == 2)
                product = signed_value(a) * std::int64_t(b);
            else
                product = std::uint64_t(a) * b;
            valid = f < 4;
            v = static_cast<Word>(f ? product >> 32 : product);
            break;
        }
        if (reg || f == 1 || f == 5)
            valid = g == 0 || (g == 32 && (f == 5 || (reg && f == 0)));
        switch (f) {
        case 0:
            v = reg && g == 32 ? a - y : a + y;
            break;
        case 1:
            v = a << (y & 31);
            break;
        case 2:
            v = signed_value(a) < signed_value(y);
            break;
        case 3:
            v = a < y;
            break;
        case 4:
            v = a ^ y;
            break;
        case 5:
            v = g == 32 ? asr(a, y & 31) : a >> (y & 31);
            break;
        case 6:
            v = a | y;
            break;
        case 7:
            v = a & y;
            break;
        }
        break;
    }
    case 15:
        valid = f == 0;
        writes = false;
        break;
    case 0x73:
        e.stop = w == 0x73 ? "ENV_CALL" : w == 0x100073 ? "BREAK" : "UNSUPPORTED";
        return e;
    default:
        valid = false;
    }
    if (!valid) {
        e.stop = "UNSUPPORTED";
        return e;
    }
    if (e.next & 3) {
        e.stop = "TARGET_MISALIGNED";
        return e;
    }
    if (writes && d) {
        e.rd = d;
        e.value = v;
        regs[d] = v;
    }
    pc = e.next;
    ++count;
    return e;
}
} // namespace rv
