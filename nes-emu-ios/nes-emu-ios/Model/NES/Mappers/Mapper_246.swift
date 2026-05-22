//
//  Mapper_246.swift
//  nes-emu-ios
//
//  Mapper 246 - 封神榜 (Feng Shen Bang) G0151-1 电路板
//
//  Reference: https://www.nesdev.org/wiki/INES_Mapper_246
//  Reference: QuickNES_Core nes_emu/mappers/mapper246.hpp
//
//  8 个寄存器位于 $6000-$6007:
//  - regs[0-3]: 8KB PRG bank, 对应 $8000/$A000/$C000/$E000
//  - regs[4-7]: 2KB CHR bank, 对应 PPU $0000/$0800/$1000/$1800
//
//  特殊行为: 读取 $FFE4-$FFE7/$FFEC-$FFEF/$FFF4-$FFF7/$FFFC-$FFFF 时,
//  PRG A17 强制置高 (regs[3] | 0x10), 确保中断向量指向 PRG 上半部分.
//
//  SRAM: $6000-$7FFF (8KB, $6000-$6007 写入时被寄存器拦截，$6800-$6FFF 电池备份)
//  镜像: 硬连线, 由 iNES header 决定
//
//  State 布局 (uint8s):
//  [0..7]: regs[0..7]
//  [8..8199]: sram (8192B)
//  [8200..16391]: chrRam (8192B)
//  Total: 16392

import Foundation
import os

private let mapper246Log = OSLog(subsystem: "com.example.nes-emu", category: "Mapper246")

class Mapper_246: MapperProtocol {
    // MARK: - 协议属性
    var hasStep: Bool { return false }
    var hasExtendedNametableMapping: Bool { return false }
    var mirroringMode: MirroringMode

    // MARK: - PRG/CHR 数据
    private let prg: [UInt8]
    private let chr: [UInt8]
    private var chrRam: [UInt8] = [UInt8](repeating: 0, count: 8192)
    private let hasChrRam: Bool

    // MARK: - 寄存器 + SRAM ($6000-$7FFF)
    private var regs: [UInt8] = [UInt8](repeating: 0, count: 8)
    private var sram: [UInt8] = [UInt8](repeating: 0, count: 0x2000)

    // MARK: - Bank 偏移量
    private var prgOffsets: [Int] = [0, 0, 0, 0]
    private var chrOffsets: [Int] = [0, 0, 0, 0]

    // MARK: - MapperState (计算属性，支持存档)
    var mapperState: MapperState {
        get {
            var u8s = self.regs
            u8s.append(contentsOf: self.sram)
            u8s.append(contentsOf: self.chrRam)
            return MapperState(
                mirroringMode: UInt8(self.mirroringMode.rawValue),
                ints: self.prgOffsets + self.chrOffsets,
                bools: [],
                uint8s: u8s,
                chr: self.hasChrRam ? self.chrRam : []
            )
        }
        set {
            self.mirroringMode = MirroringMode(rawValue: Int(newValue.mirroringMode)) ?? self.mirroringMode
            guard newValue.uint8s.count >= 16392,
                  newValue.ints.count >= 8
            else { return }

            self.prgOffsets = [newValue.ints[0], newValue.ints[1], newValue.ints[2], newValue.ints[3]]
            self.chrOffsets = [newValue.ints[4], newValue.ints[5], newValue.ints[6], newValue.ints[7]]
            self.regs = [newValue.uint8s[0], newValue.uint8s[1], newValue.uint8s[2], newValue.uint8s[3],
                         newValue.uint8s[4], newValue.uint8s[5], newValue.uint8s[6], newValue.uint8s[7]]
            self.sram = [UInt8](newValue.uint8s[8 ..< 8 + 0x2000])
            self.chrRam = [UInt8](newValue.uint8s[8 + 0x2000 ..< 8 + 0x2000 + 8192])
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

        var chrData: [UInt8] = []
        for block in aCartridge.chrBlocks {
            chrData.append(contentsOf: block)
        }
        self.hasChrRam = chrData.isEmpty
        self.chr = chrData

        os_log("Mapper_246 初始化 - PRG: %d bytes (%d banks), CHR: %d bytes, CHR RAM: %d",
               log: mapper246Log, type: .info,
               prgData.count, prgData.count / 0x2000,
               chrData.count, self.hasChrRam ? 1 : 0)

        if let safeState = aState,
           safeState.uint8s.count >= 16392,
           safeState.ints.count >= 8 {
            // 从存档恢复
            self.mirroringMode = MirroringMode(rawValue: Int(safeState.mirroringMode)) ?? self.mirroringMode
            self.prgOffsets = [safeState.ints[0], safeState.ints[1], safeState.ints[2], safeState.ints[3]]
            self.chrOffsets = [safeState.ints[4], safeState.ints[5], safeState.ints[6], safeState.ints[7]]
            self.regs = [safeState.uint8s[0], safeState.uint8s[1], safeState.uint8s[2], safeState.uint8s[3],
                         safeState.uint8s[4], safeState.uint8s[5], safeState.uint8s[6], safeState.uint8s[7]]
            self.sram = [UInt8](safeState.uint8s[8 ..< 8 + 0x2000])
            self.chrRam = [UInt8](safeState.uint8s[8 + 0x2000 ..< 8 + 0x2000 + 8192])
        } else {
            // 默认初始化: regs[3] = 0xFF (最后 bank)
            self.regs[3] = 0xFF
            self.prgOffsets[0] = Mapper_246.prgBankOffset(index: Int(regs[0]), prgCount: prgData.count)
            self.prgOffsets[1] = Mapper_246.prgBankOffset(index: Int(regs[1]), prgCount: prgData.count)
            self.prgOffsets[2] = Mapper_246.prgBankOffset(index: Int(regs[2]), prgCount: prgData.count)
            self.prgOffsets[3] = Mapper_246.prgBankOffset(index: Int(regs[3]), prgCount: prgData.count)
        }
    }

    // MARK: - Bank 偏移量
    private static func prgBankOffset(index aIndex: Int, prgCount: Int) -> Int {
        guard prgCount >= 0x2000 else { return 0 }
        return (aIndex % (prgCount / 0x2000)) * 0x2000
    }

    private static func chrBankOffset(index aIndex: Int, chrCount: Int) -> Int {
        guard chrCount >= 0x0800 else { return 0 }
        return (aIndex % (chrCount / 0x0800)) * 0x0800
    }

    private func updateOffsets() {
        for i in 0..<4 {
            prgOffsets[i] = Mapper_246.prgBankOffset(index: Int(regs[i]), prgCount: prg.count)
        }
        if !hasChrRam {
            for i in 0..<4 {
                chrOffsets[i] = Mapper_246.chrBankOffset(index: Int(regs[4 + i]), chrCount: chr.count)
            }
        }
    }

    // MARK: - CPU 读
    func cpuRead(address aAddress: UInt16) -> UInt8 {
        switch aAddress {
        case 0x6000 ..< 0x8000:
            return sram[Int(aAddress - 0x6000)]
        case 0x8000 ..< 0xA000:
            return prg[prgOffsets[0] + Int(aAddress - 0x8000)]
        case 0xA000 ..< 0xC000:
            return prg[prgOffsets[1] + Int(aAddress - 0xA000)]
        case 0xC000 ..< 0xE000:
            return prg[prgOffsets[2] + Int(aAddress - 0xC000)]
        case 0xE000 ... 0xFFFF:
            // 特殊: 读取 $FFE4-$FFE7, $FFEC-$FFEF, $FFF4-$FFF7, $FFFC-$FFFF 时 A17 强制置高
            let bank: Int
            switch aAddress & 0xFFFC {
            case 0xFFE4, 0xFFEC, 0xFFF4, 0xFFFC:
                bank = Mapper_246.prgBankOffset(index: Int(regs[3]) | 0x10, prgCount: prg.count)
            default:
                bank = prgOffsets[3]
            }
            return prg[bank + Int(aAddress - 0xE000)]
        default:
            return 0
        }
    }

    // MARK: - CPU 写
    func cpuWrite(address aAddress: UInt16, value aValue: UInt8) {
        switch aAddress {
        case 0x6000 ..< 0x6008:
            let regIndex = Int(aAddress - 0x6000)
            regs[regIndex] = aValue
            updateOffsets()
            sram[regIndex] = aValue
        case 0x6008 ..< 0x8000:
            sram[Int(aAddress - 0x6000)] = aValue
        default: break
        }
    }

    // MARK: - PPU 读
    func ppuRead(address aAddress: UInt16) -> UInt8 {
        guard aAddress < 0x2000 else { return 0 }
        if hasChrRam {
            return chrRam[Int(aAddress)]
        }
        let bankIndex = Int(aAddress / 0x0800)
        let offset = Int(aAddress % 0x0800)
        return chr[chrOffsets[bankIndex] + offset]
    }

    // MARK: - PPU 写
    func ppuWrite(address aAddress: UInt16, value aValue: UInt8) {
        guard aAddress < 0x2000 else { return }
        if hasChrRam {
            chrRam[Int(aAddress)] = aValue
        }
    }

    // MARK: - Step
    func step(input aMapperStepInput: MapperStepInput) -> MapperStepResults? {
        return nil
    }
}
