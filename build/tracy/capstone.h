// Tracy's server disassembles the code a client sends with Capstone, which
// Tracy's CMake build downloads from GitHub, to ask the client for the
// frames that the code calls. zui builds Tracy's tools from the one tarball
// it fetches, so here no architecture opens: the capture keeps the code it
// receives and asks for no more frames (server/TracyWorker.cpp,
// `AddSymbolCode`). These are the names that function reads.
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef size_t csh;
typedef enum cs_err { CS_ERR_OK = 0, CS_ERR_ARCH = 2 } cs_err;
typedef enum cs_arch { CS_ARCH_ARM, CS_ARCH_AARCH64, CS_ARCH_X86 } cs_arch;
typedef enum cs_mode { CS_MODE_ARM = 0, CS_MODE_32 = 1 << 2, CS_MODE_64 = 1 << 3 } cs_mode;
typedef enum cs_opt_type { CS_OPT_DETAIL = 2 } cs_opt_type;
typedef enum cs_opt_value { CS_OPT_ON = 3 } cs_opt_value;
enum { CS_GRP_JUMP = 1, CS_GRP_CALL = 2 };
enum { X86_OP_IMM = 2, ARM_OP_IMM = 2, AARCH64_OP_IMM = 2 };

typedef struct cs_operand { int type; int64_t imm; } cs_operand;
typedef struct cs_operands { uint8_t op_count; cs_operand operands[8]; } cs_operands;
typedef struct cs_detail {
    uint8_t groups[8];
    uint8_t groups_count;
    cs_operands x86;
    cs_operands arm;
    cs_operands aarch64;
} cs_detail;
typedef struct cs_insn { uint64_t address; cs_detail* detail; } cs_insn;

static inline cs_err cs_open(cs_arch arch, cs_mode mode, csh* handle) {
    (void)arch;
    (void)mode;
    *handle = 0;
    return CS_ERR_ARCH;
}
static inline cs_err cs_option(csh handle, cs_opt_type type, size_t value) {
    (void)handle;
    (void)type;
    (void)value;
    return CS_ERR_ARCH;
}
static inline size_t cs_disasm(csh handle, const uint8_t* code, size_t size, uint64_t address, size_t count, cs_insn** insn) {
    (void)handle;
    (void)code;
    (void)size;
    (void)address;
    (void)count;
    *insn = NULL;
    return 0;
}
static inline void cs_free(cs_insn* insn, size_t count) {
    (void)insn;
    (void)count;
}
static inline cs_err cs_close(csh* handle) {
    *handle = 0;
    return CS_ERR_OK;
}
