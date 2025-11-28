import Foundation
import os

private let mapper246Log = OSLog(subsystem: "com.example.nes-emu", category: "Mapper246")

class Mapper_246: MapperProtocol {
    // MARK: - 协议属性
    var hasStep: Bool { return false }
    var hasExtendedNametableMapping: Bool { return false }
    let mirroringMode: MirroringMode // 硬连线垂直镜像
    var mapperState: MapperState

    // MARK: - Bank切换状态
    private var selectedPrgBank: Int = 0 // 当前选中的PRG Bank（0-31）
    private var selectedChrBank: Int = 0 // 当前选中的CHR Bank（0-63）
    
    // MARK: - 原始PRG/CHR块（不合并，保留Bank结构）
    private let prgBlocks: [[UInt8]]
    private let chrBlocks: [[UInt8]]
    
    // MARK: - SRAM
    private var sram: [UInt8] = [UInt8](repeating: 0, count: 8192) // 0x6000-0x7FFF

    // MARK: - 初始化
    init(withCartridge aCartridge: CartridgeProtocol) {
        // 硬连线垂直镜像（修正镜像模式null问题）
        self.mirroringMode = .vertical
        os_log("Mapper_246初始化 - 强制垂直镜像模式", log: mapper246Log, type: .info)
        
        // 保存原始PRG/CHR块（用于Bank切换）
        self.prgBlocks = aCartridge.prgBlocks
        self.chrBlocks = aCartridge.chrBlocks
        os_log("Mapper_246加载PRG块数：%d（每块16KB），CHR块数：%d（每块8KB）",
               log: mapper246Log, type: .info,
               prgBlocks.count, chrBlocks.count)
        
        // 初始化MapperState（传入正确参数）
        self.mapperState = MapperState(
            mirroringMode: mirroringMode.rawValue,
            ints: [selectedPrgBank, selectedChrBank], // 保存Bank状态
            bools: [],
            uint8s: [],
            chr: []
        )
        
        os_log("Mapper_246初始化完成 - 默认PRG Bank：%d，CHR Bank：%d",
               log: mapper246Log, type: .info,
               selectedPrgBank, selectedChrBank)
    }

    // MARK: - CPU读（支持Bank切换）
    func cpuRead(address aAddress: UInt16) -> UInt8 {
        switch aAddress {
        case 0x6000 ..< 0x8000: // SRAM
            let offset = Int(aAddress - 0x6000)
            let value = sram[offset]
            os_log("Mapper_246 CPU读SRAM[0x%04X] = 0x%02X",
                   log: mapper246Log, type: .debug,
                   offset, value)
            return value
            
        case 0x8000 ..< 0xC000: // 可切换PRG Bank（16KB）
            let bank = selectedPrgBank % prgBlocks.count // 防越界
            let offset = Int(aAddress - 0x8000)
            guard offset < prgBlocks[bank].count else {
                os_log("Mapper_246 PRG Bank %d偏移越界：0x%04X",
                       log: mapper246Log, type: .error,
                       bank, offset)
                return 0
            }
            let value = prgBlocks[bank][offset]
            os_log("Mapper_246 CPU读PRG Bank %d[0x%04X] = 0x%02X",
                   log: mapper246Log, type: .debug,
                   bank, offset, value)
            return value
            
        case 0xC000 ... 0xFFFF: // 固定最后一个PRG Bank（16KB）
            let bank = prgBlocks.count - 1
            let offset = Int(aAddress - 0xC000)
            guard offset < prgBlocks[bank].count else {
                os_log("Mapper_246 最后PRG Bank %d偏移越界：0x%04X",
                       log: mapper246Log, type: .error,
                       bank, offset)
                return 0
            }
            let value = prgBlocks[bank][offset]
            os_log("Mapper_246 CPU读最后PRG Bank %d[0x%04X] = 0x%02X",
                   log: mapper246Log, type: .debug,
                   bank, offset, value)
            return value
            
        default:
            os_log("Mapper_246 CPU读无效地址：0x%04X",
                   log: mapper246Log, type: .error,
                   aAddress)
            return 0
        }
    }

    // MARK: - CPU写（Bank切换寄存器）
    func cpuWrite(address aAddress: UInt16, value aValue: UInt8) {
        switch aAddress {
        case 0x6000 ..< 0x8000: // 写SRAM或PRG Bank选择
            let offset = Int(aAddress - 0x6000)
            if offset == 0 { // 假设0x6000地址用于选择PRG Bank（低5位）
                selectedPrgBank = Int(aValue & 0x1F) // 低5位（0-31）
                mapperState.ints[0] = selectedPrgBank // 更新状态
                os_log("Mapper_246 切换PRG Bank到：%d（值：0x%02X）",
                       log: mapper246Log, type: .info,
                       selectedPrgBank, aValue)
            } else { // 其他地址写SRAM
                sram[offset] = aValue
                os_log("Mapper_246 CPU写SRAM[0x%04X] = 0x%02X",
                       log: mapper246Log, type: .debug,
                       offset, aValue)
            }
            
        case 0x8000 ... 0xFFFF: // CHR Bank选择（低6位）
            selectedChrBank = Int(aValue & 0x3F) // 低6位（0-63）
            mapperState.ints[1] = selectedChrBank // 更新状态
            os_log("Mapper_246 切换CHR Bank到：%d（值：0x%02X）",
                   log: mapper246Log, type: .info,
                   selectedChrBank, aValue)
            
        default:
            os_log("Mapper_246 CPU写无效地址：0x%04X",
                   log: mapper246Log, type: .error,
                   aAddress)
        }
    }

    // MARK: - PPU读（支持CHR Bank切换）
    func ppuRead(address aAddress: UInt16) -> UInt8 {
        guard aAddress < 0x2000 else {
            os_log("Mapper_246 PPU读无效地址：0x%04X（超出0x1FFF）",
                   log: mapper246Log, type: .error,
                   aAddress)
            return 0
        }
        
        let bank = selectedChrBank % chrBlocks.count // 防越界
        let offset = Int(aAddress)
        guard offset < chrBlocks[bank].count else {
            os_log("Mapper_246 CHR Bank %d偏移越界：0x%04X",
                   log: mapper246Log, type: .error,
                   bank, offset)
            return 0
        }
        
        let value = chrBlocks[bank][offset]
        os_log("Mapper_246 PPU读CHR Bank %d[0x%04X] = 0x%02X",
               log: mapper246Log, type: .debug,
               bank, offset, value)
        return value
    }

    // MARK: - PPU写（CHR-ROM通常不可写，若为RAM则支持）
    func ppuWrite(address aAddress: UInt16, value aValue: UInt8) {
        guard aAddress < 0x2000 else {
            os_log("Mapper_246 PPU写无效地址：0x%04X",
                   log: mapper246Log, type: .error,
                   aAddress)
            return
        }
        
        // 若CHR为RAM则允许写，否则忽略（Mapper 246通常为CHR-ROM）
        os_log("Mapper_246 PPU写CHR Bank %d[0x%04X] = 0x%02X（CHR-ROM忽略）",
               log: mapper246Log, type: .debug,
               selectedChrBank, Int(aAddress), aValue)
    }

    // MARK: - Step方法（无逻辑）
    func step(input aMapperStepInput: MapperStepInput) -> MapperStepResults? {
        return nil
    }
}

// 确保MirroringMode的rawValue可正常输出
extension MirroringMode {
    var rawValue: UInt8 {
        switch self {
        case .horizontal: return 0
        case .vertical: return 1
        default: return 0
        }
    }
}
