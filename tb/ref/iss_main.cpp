#include "iss_ref.h"
#include <fstream>
#include <iostream>
#include <map>
#include <regex>
#include <sstream>
#include <stdexcept>
using namespace rv;
static std::ofstream output(const std::string &path) {
    std::ofstream f(path);
    f.exceptions(std::ios::failbit | std::ios::badbit);
    return f;
}
int main(int argc, char **argv) {
    try {
        if (argc < 2 || argc % 2 != 0)
            throw std::runtime_error("usage: iss_ref program.hex [--option value ...]");
        std::map<std::string, std::string> opts = {
            {"--max-insns", "10000"},  {"--trace", "expected.csv"},   {"--regs", "expected.regs"},
            {"--mem", "expected.mem"}, {"--status", "expected.json"}, {"--data", ""},
            {"--manifest", ""}};
        for (int i = 2; i < argc; i += 2)
            opts.at(argv[i]) = argv[i + 1];
        Image program = read_image(argv[1], 1024);
        if (program.empty())
            throw std::runtime_error("empty program");
        Word stop_pc = 4 * (program.size() - 1), cause = 4, stop_instr = 0x00102003;
        if (!opts["--manifest"].empty()) {
            std::ifstream f(opts["--manifest"]);
            std::ostringstream s;
            s << f.rdbuf();
            std::string json = s.str();
            std::smatch m;
            if (!std::regex_search(json, m, std::regex("\"stop_pc\"\\s*:\\s*\"([0-9a-fA-F]{8})\"")))
                throw std::runtime_error("invalid manifest stop_pc");
            stop_pc = std::stoul(m[1], nullptr, 16);
            if (!std::regex_search(json, m, std::regex("\"cause\"\\s*:\\s*([46])\\b")))
                throw std::runtime_error("invalid manifest cause");
            cause = std::stoul(m[1]);
            if (std::regex_search(json, m, std::regex("\"fault_instr\"\\s*:\\s*\"([0-9a-fA-F]{8})\"")))
                stop_instr = std::stoul(m[1], nullptr, 16);
            else if (cause == 6)
                throw std::runtime_error("store fault requires fault_instr");
        }
        Model model(program, opts["--data"].empty() ? Image{} : read_image(opts["--data"], 4096));
        auto trace = output(opts["--trace"]);
        trace << "seq,pc,instr,rd,rd_value,store_addr,store_data,store_size,load_addr,next_pc\n";
        const auto &limit_text = opts.at("--max-insns");
        if (limit_text.empty() || limit_text.find_first_not_of("0123456789") != std::string::npos)
            throw std::runtime_error("invalid instruction limit");
        const auto limit = std::stoull(limit_text);
        if ((stop_pc & 3) || stop_pc / 4 >= program.size())
            throw std::runtime_error("invalid stop PC");
        Event e;
        for (;;) {
            if (model.count == limit) {
                // A terminal fault after the last allowed retirement costs no instruction.
                Model probe = model;
                e = probe.step();
                if (e.stop.empty() || model.pc != stop_pc)
                    e.stop = "LIMIT";
                break;
            }
            e = model.step();
            if (!e.stop.empty())
                break;
            trace << model.count - 1 << ',' << hex(e.pc) << ',' << hex(e.instr) << ','
                  << (e.rd ? std::to_string(e.rd) : "-") << ',' << (e.rd ? hex(e.value) : "-") << ','
                  << (e.size ? hex(e.addr) : "-") << ',' << (e.size ? hex(e.data) : "-") << ','
                  << (e.size ? std::to_string(e.size) : "-") << ',' << (e.load ? hex(e.addr) : "-")
                  << ',' << hex(e.next) << '\n';
        }
        auto regs = output(opts["--regs"]), mem = output(opts["--mem"]),
             status = output(opts["--status"]);
        for (auto v : model.regs)
            regs << hex(v) << '\n';
        for (auto b : model.ram)
            mem << hex(b, 2) << '\n';
        status << "{\"reason\":\"" << e.stop << "\",\"pc\":\"" << hex(e.pc) << "\",\"instr\":\""
               << hex(e.instr)
               << "\",\"cause\":" << (e.stop == "MISALIGNED" ? std::to_string(e.cause) : "null")
               << ",\"retired_count\":" << model.count << "}\n";
        trace.close();
        regs.close();
        mem.close();
        status.close();
        return e.pc == stop_pc && e.stop == "MISALIGNED" && e.cause == cause && e.instr == stop_instr
                   ? 0
                   : 1;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 2;
    }
}
