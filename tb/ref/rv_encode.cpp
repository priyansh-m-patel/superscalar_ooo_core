#include "rv_encode.h"
#include <algorithm>
#include <fstream>
#include <sstream>
#include <stdexcept>

namespace rv {
static long long number(const std::string &s) {
    size_t end;
    auto first = s.find_first_not_of("+-");
    bool hex = first != s.npos && (s.compare(first, 2, "0x") == 0 || s.compare(first, 2, "0X") == 0);
    auto n = std::stoll(s, &end, hex ? 16 : 10);
    if (end != s.size())
        throw std::runtime_error("invalid integer " + s);
    return n;
}
static Word field(long long n, long long low, long long high) {
    if (n < low || n > high)
        throw std::runtime_error("operand out of range");
    return static_cast<Word>(n);
}
static Word reg(const std::string &s) {
    if (s.size() < 2 || s[0] != 'x' || s.find_first_not_of("0123456789", 1) != s.npos)
        throw std::runtime_error("invalid register " + s);
    return field(std::stoll(s.substr(1)), 0, 31);
}
Word encode(const std::string &line, Word pc, const std::map<std::string, Word> &labels) {
    std::string tokens = line;
    for (char &c : tokens)
        if (c == ',' || c == '(' || c == ')')
            c = ' ';
    std::istringstream in(tokens);
    std::string op, s;
    in >> op;
    std::vector<std::string> args;
    while (in >> s)
        args.push_back(s);
    auto need = [&](unsigned n) {
        if (args.size() != n)
            throw std::runtime_error("wrong operand count for " + op);
    };
    auto target = [&](const std::string &label, int bits) {
        auto it = labels.find(label);
        auto n = it == labels.end() ? number(label) : static_cast<long long>(it->second) - pc;
        if (n % 4)
            throw std::runtime_error("target must be word aligned");
        return field(n, -(1 << (bits - 1)), (1 << (bits - 1)) - 2);
    };
    if (op == "nop" || op == "ecall" || op == "ebreak" || op == "fence") {
        need(0);
        return op == "nop" ? 0x13 : op == "ecall" ? 0x73 : op == "ebreak" ? 0x100073 : 0x0ff0000f;
    }
    if (op == ".word") {
        need(1);
        return field(number(args[0]), -2147483648LL, 4294967295LL);
    }
    if (op == "lui" || op == "auipc" || op == "jal") {
        need(2);
        Word d = reg(args[0]) << 7;
        if (op != "jal")
            return (field(number(args[1]), -524288, 1048575) << 12) | d | (op == "lui" ? 0x37 : 0x17);
        Word n = target(args[1], 21);
        return ((n & 0x100000) << 11) | (n & 0xff000) | ((n & 0x800) << 9) | ((n & 0x7fe) << 20) | d |
               0x6f;
    }
    static const std::map<std::string, Word> branch = {{"beq", 0}, {"bne", 1},  {"blt", 4},
                                                       {"bge", 5}, {"bltu", 6}, {"bgeu", 7}};
    need(3);
    if (branch.count(op)) {
        Word n = target(args[2], 13);
        return ((n & 0x1000) << 19) | ((n & 0x7e0) << 20) | (reg(args[1]) << 20) | (reg(args[0]) << 15) |
               (branch.at(op) << 12) | ((n & 0x1e) << 7) | ((n & 0x800) >> 4) | 0x63;
    }
    static const std::map<std::string, Word> memory = {{"lb", 0},  {"lh", 1},  {"lw", 2},
                                                       {"lbu", 4}, {"lhu", 5}, {"sb", 0},
                                                       {"sh", 1},  {"sw", 2},  {"jalr", 0}};
    if (memory.count(op)) {
        Word n = field(number(args[1]), -2048, 2047), r = reg(args[0]), base = reg(args[2]) << 15,
             f = memory.at(op) << 12;
        if (op[0] == 's')
            return ((n & 0xfe0) << 20) | (r << 20) | base | f | ((n & 31) << 7) | 0x23;
        return (n << 20) | base | f | (r << 7) | (op == "jalr" ? 0x67 : 3);
    }
    static const std::map<std::string, Word> alu = {
        {"add", 0}, {"sub", 0}, {"sll", 1}, {"slt", 2}, {"sltu", 3}, {"xor", 4},    {"srl", 5},
        {"sra", 5}, {"or", 6},  {"and", 7}, {"mul", 0}, {"mulh", 1}, {"mulhsu", 2}, {"mulhu", 3}};
    bool immediate = op.back() == 'i' || op == "sltiu";
    std::string name = op == "sltiu" ? "sltu" : immediate ? op.substr(0, op.size() - 1) : op;
    if (!alu.count(name) || op == "sltui" || (immediate && (name == "sub" || name[0] == 'm')))
        throw std::runtime_error("unknown opcode " + op);
    Word upper = name == "sub" || name == "sra" ? 32 : name[0] == 'm' ? 1 : 0;
    Word rhs = immediate ? field(number(args[2]), -2048, 2047) : reg(args[2]);
    if (immediate && (alu.at(name) == 1 || alu.at(name) == 5))
        rhs = field(number(args[2]), 0, 31);
    return (upper << 25) | (rhs << 20) | (reg(args[1]) << 15) | (alu.at(name) << 12) |
           (reg(args[0]) << 7) | (immediate ? 0x13 : 0x33);
}
void write_image(const std::string &path, const Image &image) {
    std::ofstream out(path);
    out.exceptions(std::ios::badbit | std::ios::failbit);
    for (auto w : image)
        out << hex(w) << '\n';
    out.close();
}
} // namespace rv
