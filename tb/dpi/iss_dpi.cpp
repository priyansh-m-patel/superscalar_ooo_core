#include "iss_ref.h"
#include <cstdio>
#include <exception>

extern "C" void *rv_create(const char *imem, const char *dmem) {
    try {
        return new rv::Model(rv::read_image(imem, 1024), rv::read_image(dmem, 4096));
    } catch (const std::exception &e) {
        std::fprintf(stderr, "DPI initialization: %s\n", e.what());
        return nullptr;
    }
}
extern "C" int rv_commit(void *handle, unsigned pc, unsigned instr, unsigned next, unsigned rd,
                         unsigned value, unsigned size, unsigned addr, unsigned data, int load) {
    auto *m = static_cast<rv::Model *>(handle);
    if (!m)
        return 0;
    const auto seq = m->count;
    auto e = m->step();
    bool ok = e.stop.empty() && e.pc == pc && e.instr == instr && e.next == next && e.rd == rd &&
              (!rd || e.value == value) && e.size == size && e.load == bool(load) &&
              (!(size || load) || e.addr == addr) && (!size || e.data == data);
    if (!ok)
        std::fprintf(stderr, "DPI seq=%llu expected pc=%08x rd=%u val=%08x addr=%08x next=%08x\n",
                     seq, e.pc, e.rd, e.value, e.addr, e.next);
    return ok;
}
extern "C" int rv_terminal(void *handle, unsigned pc, unsigned cause) {
    auto *m = static_cast<rv::Model *>(handle);
    if (!m)
        return 0;
    auto e = m->step();
    return e.stop == "MISALIGNED" && e.pc == pc && e.cause == cause;
}
extern "C" void rv_destroy(void *handle) {
    delete static_cast<rv::Model *>(handle);
}
extern "C" void rv_reset(void *handle) {
    static_cast<rv::Model *>(handle)->reset();
}
