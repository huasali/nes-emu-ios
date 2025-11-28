import Foundation
import os

private let mapper198Log = OSLog(subsystem: "com.example.nes-emu", category: "Mapper198")

class Mapper_198: MapperProtocol {
    // MARK: - 协议属性
    var hasStep: Bool { return false }
    var hasExtendedNametableMapping: Bool { return false }
    var mirroringMode: MirroringMode // 支持动态切换（部分卡带）
    var mapperState: MapperState

    // MARK: - Bank切换状态
    private var selectedPrgBank: Int = 0 // 0-15（16KB PRG Bank）
    private var selectedChrBank: Int = 0 // 0-15（8KB CHR Bank）
    
    // MARK: - 原始ROM块（保留Bank结构）
    private let prgBlocks: [[UInt8]]
    private let chrBlocks: [[UInt8]]
    
    // MARK: - 镜像模式控制（部分卡带支持位切换）
    private let isMirroringControllable: Bool // 是否支持动态镜像

    // MARK: - 初始化
    init(withCartridge aCartridge: CartridgeProtocol) {
        // 初始化镜像模式：优先用ROM头，若支持动态切换则默认垂直
        self.isMirroringControllable = aCartridge.header.mapperIdentifier == .Mapper198
        self.mirroringMode = aCartridge.header.mirroringMode
        
        // 保存原始PRG/CHR块（用于Bank切换）
        self.prgBlocks = aCartridge.prgBlocks
        self.chrBlocks = aCartridge.chrBlocks
        
        // 初始化MapperState（存储Bank和镜像状态）
        self.mapperState = MapperState(
            mirroringMode: self.mirroringMode.rawValue,
            ints: [selectedPrgBank, selectedChrBank],
            bools: [isMirroringControllable],
            uint8s: [],
            chr: []
        )
        
        os_log("Mapper_198初始化 - PRG块数：%d（16KB/块），CHR块数：%d（8KB/块），镜像模式：%@，动态镜像：%d",
               log: mapper198Log, type: .info,
               prgBlocks.count, chrBlocks.count,
               mirroringMode.description, isMirroringControllable ? 1 : 0)
    }

    // MARK: - CPU读（地址映射）
    func cpuRead(address aAddress: UInt16) -> UInt8 {
        switch aAddress {
        case 0x8000 ..< 0xC000: // 可切换PRG Bank（16KB）
            let bank = selectedPrgBank % prgBlocks.count // 防越界（适配128/256KB PRG）
            let offset = Int(aAddress - 0x8000)
            guard offset < prgBlocks[bank].count else {
                os_log("Mapper_198 PRG Bank %d偏移越界：0x%04X",
                       log: mapper198Log, type: .error,
                       bank, offset)
                return 0
            }
            let value = prgBlocks[bank][offset]
            os_log("Mapper_198 CPU读PRG Bank %d[0x%04X] = 0x%02X",
                   log: mapper198Log, type: .debug,
                   bank, offset, value)
            return value
            
        case 0xC000 ... 0xFFFF: // 固定最后PRG Bank（16KB）
            let bank = prgBlocks.count - 1
            let offset = Int(aAddress - 0xC000)
            guard offset < prgBlocks[bank].count else {
                os_log("Mapper_198 最后PRG Bank %d偏移越界：0x%04X",
                       log: mapper198Log, type: .error,
                       bank, offset)
                return 0
            }
            let value = prgBlocks[bank][offset]
            os_log("Mapper_198 CPU读最后PRG Bank %d[0x%04X] = 0x%02X",
                   log: mapper198Log, type: .debug,
                   bank, offset, value)
            return value
            
        default: // 0x6000-0x7FFF无SRAM，返回0；其他地址忽略
            os_log("Mapper_198 CPU读无效地址：0x%04X（无SRAM）",
                   log: mapper198Log, type: .debug,
                   aAddress)
            return 0
        }
    }

    // MARK: - CPU写（Bank切换+镜像控制）
    func cpuWrite(address aAddress: UInt16, value aValue: UInt8) {
        guard aAddress >= 0x8000 else { // 仅0x8000-0xFFFF触发寄存器
            os_log("Mapper_198 CPU写无效寄存器地址：0x%04X",
                   log: mapper198Log, type: .debug,
                   aAddress)
            return
        }
        
        // 解析Mapper 198寄存器位：
        // Bit0-3: PRG Bank（0-15）
        // Bit4-7: CHR Bank（0-15）
        // Bit6-7: 部分卡带控制镜像（兼容Mapper 176）
        let prgBank = Int(aValue & 0x0F) // 低4位
        let chrBank = Int((aValue >> 4) & 0x0F) // 高4位
        
        // 更新Bank状态
        self.selectedPrgBank = prgBank
        self.selectedChrBank = chrBank
        
        // 动态镜像控制（若支持）
        if isMirroringControllable {
            let mirrorBit = (aValue >> 6) & 0x01
            self.mirroringMode = mirrorBit == 0 ? .vertical : .horizontal
            os_log("Mapper_198 切换镜像模式：%@（Bit6=%d）",
                   log: mapper198Log, type: .info,
                   mirroringMode.description, mirrorBit)
        }
        
        // 同步到MapperState
        self.mapperState.ints = [selectedPrgBank, selectedChrBank]
        self.mapperState.mirroringMode = self.mirroringMode.rawValue
        
        os_log("Mapper_198 切换Bank - PRG：%d（0x%01X），CHR：%d（0x%01X）（写入值：0x%02X）",
               log: mapper198Log, type: .info,
               prgBank, prgBank, chrBank, chrBank, aValue)
    }

    // MARK: - PPU读（CHR Bank映射）
    func ppuRead(address aAddress: UInt16) -> UInt8 {
        guard aAddress < 0x2000 else { // CHR仅0x0000-0x1FFF
            os_log("Mapper_198 PPU读无效地址：0x%04X（超出CHR范围）",
                   log: mapper198Log, type: .debug,
                   aAddress)
            return 0
        }
        
        let bank = selectedChrBank % chrBlocks.count // 防越界（适配64/128KB CHR）
        let offset = Int(aAddress)
        guard offset < chrBlocks[bank].count else {
            os_log("Mapper_198 CHR Bank %d偏移越界：0x%04X",
                   log: mapper198Log, type: .error,
                   bank, offset)
            return 0
        }
        
        let value = chrBlocks[bank][offset]
        os_log("Mapper_198 PPU读CHR Bank %d[0x%04X] = 0x%02X",
               log: mapper198Log, type: .debug,
               bank, offset, value)
        return value
    }

    // MARK: - PPU写（CHR-ROM不可写）
    func ppuWrite(address aAddress: UInt16, value aValue: UInt8) {
        os_log("Mapper_198 PPU写CHR地址：0x%04X（CHR-ROM，忽略值：0x%02X）",
               log: mapper198Log, type: .debug,
               aAddress, aValue)
        // Mapper 198为CHR-ROM，无写入逻辑
    }

    // MARK: - Step方法（无定时逻辑）
    func step(input aMapperStepInput: MapperStepInput) -> MapperStepResults? {
        return nil
    }
}

// MARK: - 辅助扩展（确保MirroringMode兼容）
extension MirroringMode: CustomStringConvertible {
    public var description: String {
        switch self {
        case .horizontal: return "水平镜像"
        case .vertical: return "垂直镜像"
        default: return "未知（\(rawValue)）"
        }
    }
}
