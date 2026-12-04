/**
 * @file GPU_Font.h
 * CPU/GPU 共用的 8 KiB 素材 BSRAM，包含 6 KiB 图块记录和 2 KiB ASCII 字模。
 * 这是片内素材工作区，和外部 Flash 双窗口不同；从 Flash 取素材时需先保证
 * 源数据已驻留，再用本库复制到素材 BSRAM，GPU 通过完整 MMIO 地址引用它。
 * CPU 访问跨到 PHY 时钟域后应答，库无需额外轮询 STATUS，但 MMIO 可能等待。
 * CPU 素材请求优先于 GPU 读取；整块装载不具备原子性，需要画面一致时先等 GPU 空闲。
 */
#ifndef GW1NR9_RV32_GPU_FONT_H
#define GW1NR9_RV32_GPU_FONT_H
#include <stdint.h>

/* 控制页只读寄存器：+00 FNT2；+04瞬时状态；+08总字节数8192；
 * +0c图块区字节数6144；+10字模区字节数2048；+14单条图块记录字节数160。
 * STATUS bit0 是 GPU 读数据有效，bit1 是 CPU 跨域访问忙，不是软件清除标志。 */
#define GPU_FONT_BASE             0x03003000u
#define GPU_FONT_MAGIC_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x00u))
#define GPU_FONT_STATUS_REG       (*(volatile uint32_t *)(GPU_FONT_BASE + 0x04u))
#define GPU_FONT_BYTES_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x08u))
#define GPU_FONT_TILE_BYTES_REG   (*(volatile uint32_t *)(GPU_FONT_BASE + 0x0cu))
#define GPU_FONT_ASCII_BYTES_REG  (*(volatile uint32_t *)(GPU_FONT_BASE + 0x10u))
#define GPU_FONT_TILE_SIZE_REG    (*(volatile uint32_t *)(GPU_FONT_BASE + 0x14u))
/* 连续数据窗口可按字节或32位字读写；ASCII 区位于该窗口内的偏移0x1800。
 * 6144字节可放38条完整160字节图块，末尾64字节不属于标准编号槽位。 */
#define GPU_FONT_DATA_BASE        0x03004000u
#define GPU_FONT_ASCII_BASE       0x03005800u
#define GPU_FONT_MAGIC_EXPECTED   0x464e5432u /* FNT2：旧 FNT1 地址布局不再适用 */
#define GPU_FONT_BYTES            8192u
#define GPU_FONT_TILE_BYTES       6144u
#define GPU_FONT_ASCII_BYTES      2048u
#define GPU_TILE_BYTES            160u
#define GPU_TILE_COUNT            38u
#define GPU_ASCII_BYTES           16u
#define GPU_ASCII_COUNT           128u
#define GPU_FONT_STATUS_READ_VALID (1u << 0)
#define GPU_FONT_STATUS_CPU_WRITE  (1u << 1) /* CPU 读写跨域操作忙 */

/**
 * 一条160字节图块：前32字节为16项小端 RGB565 调色板，后128字节为像素索引。
 * palette[0] 保留，像素索引0始终透明；其他索引选择 palette[1..15]。
 * pixels 每行8字节，共16行；每字节高半字节是左像素，低半字节是右像素。
 */
typedef struct {
    uint16_t palette[16];
    uint8_t pixels[128];
} GPU_Tile;

/** 根据槽位0..37返回图块记录的完整 CPU MMIO 地址，越界返回0；不会装入数据。 */
uint32_t GPU_TileAddress(uint32_t tileIndex);
/** 根据字符码0..127返回16字节字模的完整 CPU MMIO 地址，越界返回0。 */
uint32_t GPU_ASCIIAddress(uint32_t code);

/**
 * 写一字到素材区；byteOffset 相对 GPU_FONT_DATA_BASE，须4字节对齐且不超过8192-4。
 * @return 1=MMIO访问完成；0=参数非法且没有发出写入，不代表另有内容校验。
 */
int GPU_Font_Write32(uint32_t byteOffset, uint32_t value);
/** 同样以相对字节偏移读一字；value 须非NULL，成功写入 *value 并返回1，非法返回0。 */
int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value);
/**
 * 连续复制 wordCount 个32位字；目的 byteOffset 按4字节对齐，整个范围须在8 KiB内。
 * words 指向可正常读取的 uint32_t 数组；wordCount=0时允许NULL。
 * @return 1=复制完毕（含合法空操作）；0=参数/范围错误，检查失败时没有任何写入。
 */
int GPU_Font_LoadWords(uint32_t byteOffset, const uint32_t *words,
                       uint32_t wordCount);
/**
 * 按字节复制任意偏移/长度，不要求源或目的按4字节对齐；范围须完全落在8 KiB内。
 * byteCount=0时允许 data=NULL，byteOffset 可等于8192。
 * @return 1=复制完毕或合法空操作；0=参数/范围错误，检查失败时不写任何字节。
 */
int GPU_Font_LoadBytes(uint32_t byteOffset, const uint8_t *data,
                       uint32_t byteCount);
/**
 * 复制一条完整图块；address 为图块区的完整 CPU 地址（通常来自 TileAddress），
 * 要求4字节对齐且整条记录不越界，tile 非NULL；成功1，参数错误0。
 * 源按字节读取后显式打包，不要求 tile 源地址具备32位读取对齐。
 */
int GPU_Font_LoadTile(uint32_t address, const GPU_Tile *tile);
/**
 * 复制16行8位字模，每行一个字节，bit7在左、bit0在右。
 * address 为字模区的完整 CPU 地址，16字节对齐；rows 非NULL。
 * 成功1，参数错误0；字符编码到地址的换算使用 GPU_ASCIIAddress。
 */
int GPU_Font_LoadASCII(uint32_t address, const uint8_t rows[16]);
#endif
