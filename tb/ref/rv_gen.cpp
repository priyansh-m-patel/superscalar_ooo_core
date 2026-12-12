#include "rv_encode.h"
#include <fstream>
#include <iostream>
#include <random>
#include <stdexcept>
int main(int argc, char **argv) {
    try {
        std::map<std::string, std::string> opt = {
            {"--seed", "0"},       {"--length", "128"},    {"--dep-distance", "2"},
            {"--branch-pct", "0"}, {"--footprint", "256"}, {"--out-dir", "."},
            {"--waw-pct", "0"},    {"--memory-pct", "40"}, {"--alias-pct", "0"}};
        if (argc % 2 != 1)
            throw std::runtime_error("expected option/value pairs");
        for (int i = 1; i < argc; i += 2)
            opt.at(argv[i]) = argv[i + 1];
        for (const auto &option : opt) {
            if (option.first == "--out-dir")
                continue;
            if (option.second.empty() ||
                option.second.find_first_not_of("0123456789") != std::string::npos)
                throw std::runtime_error("invalid argument " + option.first);
        }
        auto length = std::stoul(opt["--length"]), dist = std::stoul(opt["--dep-distance"]),
             footprint = std::stoul(opt["--footprint"]), branches = std::stoul(opt["--branch-pct"]);
        auto waw = std::stoul(opt["--waw-pct"]), memory = std::stoul(opt["--memory-pct"]),
             alias = std::stoul(opt["--alias-pct"]);
        if (waw > 100 || memory > 100 || alias > 100)
            throw std::runtime_error("percentage outside 0..100");
        if (length < 4 || length > 1023 || !dist || dist > length || footprint < 4 ||
            footprint > 16384 || footprint % 4 || branches > 100)
            throw std::runtime_error("invalid generation profile");
        auto dir = opt["--out-dir"] + "/";
        std::mt19937 rng(std::stoul(opt["--seed"]));
        rv::Image code, data;
        std::vector<unsigned> history{1};
        for (unsigned i = 0; i < footprint / 4; ++i)
            data.push_back(rng());
        // x31 selects a 2 KiB data window; x1..x30 remain general destinations.
        unsigned window = (rng() % ((footprint + 2047) / 2048)) * 2048;
        code.push_back(rv::encode("lui x31," + std::to_string((window + 2048) / 4096), 0, {}));
        code.push_back(rv::encode(
            "addi x31,x31," + std::to_string(int(window) - int((window + 2048) / 4096) * 4096), 4, {}));
        std::ofstream listing(dir + "listing.txt");
        listing.exceptions(std::ios::badbit | std::ios::failbit);
        for (unsigned i = 0; i < code.size(); ++i)
            listing << rv::hex(4 * i) << " .word 0x" << rv::hex(code[i]) << '\n';
        const char *arithmetic[] = {"add", "sub", "xor", "or",  "and",  "slt",    "sltu",
                                    "sra", "sll", "srl", "mul", "mulh", "mulhsu", "mulhu"};
        for (unsigned i = 2; i < length; ++i) {
            unsigned d = 1 + rng() % 30;
            if (waw && rng() % 100 < waw)
                d = history.back();
            auto reg = [](unsigned n) { return "x" + std::to_string(n); };
            unsigned a = history[history.size() - 1 - rng() % std::min<size_t>(dist, history.size())];
            unsigned b = rng() % 31, kind = rng() % 5;
            if (memory != 40)
                kind = rng() % 100 < memory ? rng() % 2 : 2 + rng() % 3;
            std::string op;
            bool writer = true;
            if (i + 2 <= length && rng() % 100 < branches) {
                const char *controls[] = {"beq", "bne", "blt", "bge", "bltu", "bgeu"};
                op = std::string(controls[rng() % 6]) + " " + reg(a) + "," + reg(b) + ",8";
                writer = false;
            } else if (kind < 2) {
                unsigned size = rng() % 3, n = 1u << size;
                unsigned offset = rng() % (std::min<unsigned>(2048, footprint - window) / n) * n;
                if (alias && rng() % 100 < alias)
                    offset = 0;
                const char *stores[] = {"sb", "sh", "sw"};
                const char *loads[] = {"lb", "lh", "lw", "lbu", "lhu"};
                unsigned sign = rng() % 2;
                op = std::string(kind ? loads[size < 2 && sign ? size + 3 : size] : stores[size]) + " " +
                     reg(kind ? d : a) + "," + std::to_string(offset) + "(x31)";
                writer = kind != 0;
            } else if (kind == 2)
                op = "addi " + reg(d) + "," + reg(a) + "," + std::to_string(int(rng() % 4096) - 2048);
            else
                op = std::string(arithmetic[rng() % 14]) + " " + reg(d) + "," + reg(a) + "," + reg(b);
            listing << rv::hex(4 * i) << " " << op << '\n';
            code.push_back(rv::encode(op, 4 * i, {}));
            if (writer)
                history.push_back(d);
        }
        std::ofstream manifest(dir + "test.json");
        manifest.exceptions(std::ios::badbit | std::ios::failbit);
        listing << rv::hex(4 * length) << " lw x0,1(x0)\n";
        manifest << "{\"stop_pc\":\"" << rv::hex(code.size() * 4) << "\",\"cause\":4}\n";
        listing.close();
        manifest.close();
        code.push_back(0x00102003);
        rv::write_image(dir + "program.hex", code);
        rv::write_image(dir + "data.hex", data);
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 2;
    }
}
