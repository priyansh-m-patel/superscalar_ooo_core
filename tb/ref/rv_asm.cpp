#include "rv_encode.h"
#include <fstream>
#include <iostream>
#include <stdexcept>
int main(int argc, char **argv) {
    unsigned line_no = 0;
    try {
        if (argc != 4 || std::string(argv[2]) != "--out")
            throw std::runtime_error("usage: rv_asm source.s --out image.hex");
        std::ifstream in(argv[1]);
        if (!in)
            throw std::runtime_error("cannot open source");
        std::map<std::string, rv::Word> labels;
        std::vector<std::pair<unsigned, std::string>> lines;
        std::string s;
        while (std::getline(in, s)) {
            ++line_no;
            s = s.substr(0, s.find_first_of("#;"));
            auto p = s.find(':');
            if (p != s.npos) {
                auto label = s.substr(0, p);
                auto a = label.find_first_not_of(" \t");
                if (a == label.npos)
                    throw std::runtime_error("empty label");
                label = label.substr(a, label.find_last_not_of(" \t") - a + 1);
                if (!labels.emplace(label, 4 * lines.size()).second)
                    throw std::runtime_error("duplicate label " + label);
                s.erase(0, p + 1);
            }
            if (s.find_first_not_of(" \r\t") != s.npos)
                lines.emplace_back(line_no, s);
        }
        if (lines.empty() || lines.size() > 1024)
            throw std::runtime_error("invalid program length");
        rv::Image image;
        for (auto &l : lines) {
            line_no = l.first;
            image.push_back(rv::encode(l.second, 4 * image.size(), labels));
        }
        rv::write_image(argv[3], image);
    } catch (const std::exception &e) {
        std::cerr << "line " << line_no << ": " << e.what() << '\n';
        return 2;
    }
}
