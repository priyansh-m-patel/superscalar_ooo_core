#pragma once
#include "iss_ref.h"
#include <map>
namespace rv {
Word encode(const std::string &line, Word pc, const std::map<std::string, Word> &labels);
void write_image(const std::string &path, const Image &image);
} // namespace rv
