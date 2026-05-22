//
//  Mapper_198.swift
//  nes-emu-ios
//
//  Mapper 198 - MMC3 衍生版，用于吞食天地中文版等
//
//  Reference: https://www.nesdev.org/wiki/INES_Mapper_198
//
//  基于 MMC3 (Mapper 4)，特殊之处：
//  - PRG ROM: 640KB（第一芯片 512KB + 第二芯片 128KB）
//    固定 bank 使用第二芯片的 bank $4E 和 $4F
//  - CHR: 仅 CHR-RAM (8KB)
//  - WRAM: $5000-$5FFF (4KB, 无电池备份) + $6000-$7FFF (8KB, 电池备份)
//  - 完整 MMC3 扫描线 IRQ
//
//  MMC3 寄存器 ($8000-$FFFF, 偶地址=选择, 奇地址=数据):
//  - $8000-$9FFF (偶): Bank选择 + PRG/CHR模式
//  - $8001-$9FFF (奇): Bank数据
//  - $A000-$BFFF (偶): 镜像控制
//  - $C000-$DFFF (偶): IRQ 锁存器
//  - $C001-$DFFF (奇): IRQ 重载
//  - $E000-$FFFF (偶): IRQ 禁用
//  - $E001-$FFFF (奇): IRQ 启用
//
//  State 布局 (uint8s):
//  [0]: bankSelect
//  [1..8]: registers[0..7]
//  [9]: prgMode, [10]: chrMode, [11]: irqReload, [12]: irqCounter
//  [13..8204]: sram (8192B)
//  [8205..12299]: wram5000 (4096B)
//  [12300..20491]: chrRam (8192B)
//  Total: 20493

import Foundation
import os

private let mapper198Log = OSLog(subsystem: "com.example.nes-emu", category: "Mapper198")

class Mapper_198: MapperProtocol {
    // MARK: - 协议属性
    let hasStep: Bool = true
    let hasExtendedNametableMapping: Bool = false
    var mirroringMode: MirroringMode

    // MARK: - PRG/CHR 数据
    private let prg: [UInt8]
    private var chrRam: [UInt8] = [UInt8](repeating: 0, count: 8192)

    // MARK: - WRAM
    private var sram: [UInt8] = [UInt8](repeating: 0, count: 8192)
    private var wram5000: [UInt8] = [UInt8](repeating: 0, count: 4096)

    // MARK: - MMC3 寄存器
    private var bankSelect: UInt8 = 0
    private var registers: [UInt8] = [UInt8](repeating: 0, count: 8)
    private var prgMode: UInt8 = 0
    private var chrMode: UInt8 = 0

    // MARK: - Bank 偏移量
    private var prgOffsets: [Int] = [0, 0, 0, 0]
    private var chrOffsets: [Int] = [Int](repeating: 0, count: 8)

    // MARK: - IRQ
    private var irqReload: UInt8 = 0
    private var irqCounter: UInt8 = 0
    private var irqEnable: Bool = false

    // MARK: - MapperState (计算属性，支持存档)
    var mapperState: MapperState {
        get {
            var u8s: [UInt8] = [self.bankSelect]
                + self.registers
                + [self.prgMode, self.chrMode, self.irqReload, self.irqCounter]
            u8s.append(contentsOf: self.sram)
            u8s.append(contentsOf: self.wram5000)
            u8s.append(contentsOf: self.chrRam)
            return MapperState(
                mirroringMode: UInt8(self.mirroringMode.rawValue),
                ints: self.prgOffsets + self.chrOffsets,
                bools: [self.irqEnable],
                uint8s: u8s,
                chr: self.chrRam
            )
        }
        set {
            self.mirroringMode = MirroringMode(rawValue: Int(newValue.mirroringMode)) ?? self.mirroringMode
            guard newValue.uint8s.count >= 20493,
                  newValue.bools.count >= 1,
                  newValue.ints.count >= 12
            else { return }

            self.prgOffsets = [newValue.ints[0], newValue.ints[1], newValue.ints[2], newValue.ints[3]]
            self.chrOffsets = [newValue.ints[4], newValue.ints[5], newValue.ints[6], newValue.ints[7],
                               newValue.ints[8], newValue.ints[9], newValue.ints[10], newValue.ints[11]]
            self.irqEnable = newValue.bools[0]
            self.bankSelect = newValue.uint8s[0]
            self.registers = [newValue.uint8s[1], newValue.uint8s[2], newValue.uint8s[3], newValue.uint8s[4],
                              newValue.uint8s[5], newValue.uint8s[6], newValue.uint8s[7], newValue.uint8s[8]]
            self.prgMode = newValue.uint8s[9]
            self.chrMode = newValue.uint8s[10]
            self.irqReload = newValue.uint8s[11]
            self.irqCounter = newValue.uint8s[12]
            self.sram = [UInt8](newValue.uint8s[13 ..< 13 + 8192])
            self.wram5000 = [UInt8](newValue.uint8s[13 + 8192 ..< 13 + 8192 + 4096])
            self.chrRam = [UInt8](newValue.uint8s[13 + 8192 + 4096 ..< 13 + 8192 + 4096 + 8192])
        }
    }

    // MARK: - 初始化
    init(withCartridge aCartridge: CartridgeProtocol, state aState: MapperState? = nil) {
        self.mirroringMode = aCartridge.header.mirroringMode

        var prgData: [UInt8] = []
        for block in aCartridge.prgBlocks {
            prgData.append(contentsOf: block)
        }
        self.prg = prgData

        os_log("Mapper_198 初始化 - PRG: %d bytes (%d banks)",
               log: mapper198Log, type: .info,
               prgData.count, prgData.count / 0x2000)

        if let safeState = aState,
           safeState.uint8s.count >= 20493,
           safeState.bools.count >= 1,
           safeState.ints.count >= 12 {
            // 从存档恢复
            self.mirroringMode = MirroringMode(rawValue: Int(safeState.mirroringMode)) ?? self.mirroringMode
            self.prgOffsets = [safeState.ints[0], safeState.ints[1], safeState.ints[2], safeState.ints[3]]
            self.chrOffsets = [safeState.ints[4], safeState.ints[5], safeState.ints[6], safeState.ints[7],
                               safeState.ints[8], safeState.ints[9], safeState.ints[10], safeState.ints[11]]
            self.irqEnable = safeState.bools[0]
            self.bankSelect = safeState.uint8s[0]
            self.registers = [safeState.uint8s[1], safeState.uint8s[2], safeState.uint8s[3], safeState.uint8s[4],
                              safeState.uint8s[5], safeState.uint8s[6], safeState.uint8s[7], safeState.uint8s[8]]
            self.prgMode = safeState.uint8s[9]
            self.chrMode = safeState.uint8s[10]
            self.irqReload = safeState.uint8s[11]
            self.irqCounter = safeState.uint8s[12]
            self.sram = [UInt8](safeState.uint8s[13 ..< 13 + 8192])
            self.wram5000 = [UInt8](safeState.uint8s[13 + 8192 ..< 13 + 8192 + 4096])
            self.chrRam = [UInt8](safeState.uint8s[13 + 8192 + 4096 ..< 13 + 8192 + 4096 + 8192])
        } else {
            // 默认初始化
            self.prgOffsets[0] = Mapper_198.prgBankOffset(index: 0, prgCount: prgData.count)
            self.prgOffsets[1] = Mapper_198.prgBankOffset(index: 1, prgCount: prgData.count)
            self.prgOffsets[2] = Mapper_198.prgBankOffset(index: -2, prgCount: prgData.count)
            self.prgOffsets[3] = Mapper_198.prgBankOffset(index: -1, prgCount: prgData.count)
        }
    }

    // MARK: - Bank 偏移量计算
    private static func prgBankOffset(index aIndex: Int, prgCount: Int) -> Int {
        guard prgCount >= 0x2000 else { return 0 }
        let totalBanks = prgCount / 0x2000
        var i = aIndex
        if i >= 0x80 { i -= 0x100 }
        if i < 0 {
            i = (totalBanks + i) % totalBanks
            if i < 0 { i += totalBanks }
        } else {
            i %= totalBanks
        }
        return i * 0x2000
    }

    private func updateOffsets() {
        switch prgMode {
        case 0:
            prgOffsets[0] = Mapper_198.prgBankOffset(index: Int(registers[6]), prgCount: prg.count)
            prgOffsets[1] = Mapper_198.prgBankOffset(index: Int(registers[7]), prgCount: prg.count)
            prgOffsets[2] = Mapper_198.prgBankOffset(index: -2, prgCount: prg.count)
            prgOffsets[3] = Mapper_198.prgBankOffset(index: -1, prgCount: prg.count)
        case 1:
            prgOffsets[0] = Mapper_198.prgBankOffset(index: -2, prgCount: prg.count)
            prgOffsets[1] = Mapper_198.prgBankOffset(index: Int(registers[7]), prgCount: prg.count)
            prgOffsets[2] = Mapper_198.prgBankOffset(index: Int(registers[6]), prgCount: prg.count)
            prgOffsets[3] = Mapper_198.prgBankOffset(index: -1, prgCount: prg.count)
        default: break
        }
    }

    // MARK: - CPU 读
    func cpuRead(address aAddress: UInt16) -> UInt8 {
        switch aAddress {
        case 0x5000 ..< 0x6000:
            let offset = Int(aAddress - 0x5000)
            return offset < wram5000.count ? wram5000[offset] : 0
        case 0x6000 ..< 0x8000:
            return sram[Int(aAddress - 0x6000)]
        case 0x8000 ... 0xFFFF:
            let bank = Int((aAddress - 0x8000) / 0x2000)
            let offset = Int((aAddress - 0x8000) % 0x2000)
            let finalOffset = prgOffsets[bank] + offset
            return finalOffset < prg.count ? prg[finalOffset] : 0
        default:
            return 0
        }
    }

    // MARK: - CPU 写
    func cpuWrite(address aAddress: UInt16, value aValue: UInt8) {
        switch aAddress {
        case 0x5000 ..< 0x6000:
            let offset = Int(aAddress - 0x5000)
            if offset < wram5000.count { wram5000[offset] = aValue }
        case 0x6000 ..< 0x8000:
            sram[Int(aAddress - 0x6000)] = aValue
        case 0x8000 ... 0xFFFF:
            writeMMC3Register(address: aAddress, value: aValue)
        default: break
        }
    }

    // MARK: - MMC3 寄存器写入
    private func writeMMC3Register(address aAddress: UInt16, value aValue: UInt8) {
        let isEven = (aAddress & 0x0001) == 0
        switch aAddress {
        case 0x8000 ... 0x9FFF:
            if isEven {
                bankSelect = aValue & 0x07
                prgMode = (aValue >> 6) & 0x01
                chrMode = (aValue >> 7) & 0x01
                updateOffsets()
            } else {
                registers[Int(bankSelect)] = aValue
                updateOffsets()
            }
        case 0xA000 ... 0xBFFF:
            if isEven {
                mirroringMode = (aValue & 0x01) == 0 ? .vertical : .horizontal
            }
        case 0xC000 ... 0xDFFF:
            if isEven { irqReload = aValue }
            else { irqCounter = 0 }
        case 0xE000 ... 0xFFFF:
            irqEnable = !isEven
        default: break
        }
    }

    // MARK: - PPU 读 (CHR-RAM)
    func ppuRead(address aAddress: UInt16) -> UInt8 {
        guard aAddress < 0x2000 else { return 0 }
        return chrRam[Int(aAddress)]
    }

    // MARK: - PPU 写 (CHR-RAM)
    func ppuWrite(address aAddress: UInt16, value aValue: UInt8) {
        guard aAddress < 0x2000 else { return }
        chrRam[Int(aAddress)] = aValue
    }

    // MARK: - 扫描线 IRQ
    func step(input aMapperStepInput: MapperStepInput) -> MapperStepResults? {
        guard aMapperStepInput.ppuCycle == 260 else {
            return MapperStepResults(requestedCPUInterrupt: nil)
        }
        let scanline = aMapperStepInput.ppuScanline
        guard scanline <= 239 || scanline == 261 else {
            return MapperStepResults(requestedCPUInterrupt: nil)
        }
        guard aMapperStepInput.ppuShowBackground || aMapperStepInput.ppuShowSprites else {
            return MapperStepResults(requestedCPUInterrupt: nil)
        }
        if irqCounter == 0 {
            irqCounter = irqReload
        } else {
            irqCounter &-= 1
            if irqCounter == 0 && irqEnable {
                return MapperStepResults(requestedCPUInterrupt: .irq)
            }
        }
        return MapperStepResults(requestedCPUInterrupt: nil)
    }
}
