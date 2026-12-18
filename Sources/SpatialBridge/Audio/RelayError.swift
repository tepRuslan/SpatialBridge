import Darwin
import Foundation

enum RelayError: LocalizedError {
    case unsupportedMac
    case sourceProcessChanged
    case sourceNotRunning
    case sourceNotProducingAudio
    case noOutputDevice
    case unsupportedTapFormat(String)
    case rendererFailed(String)
    case captureFailed(String)
    case captureTimedOut
    case cleanupFailed(String)

    init(captureError: NSError) {
        if captureError.code == Int(MACH_RCV_TIMED_OUT) {
            self = .captureTimedOut
        } else {
            self = .captureFailed(captureError.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
    }

    var errorDescription: String? {
        switch self {
        case .unsupportedMac:
            "Для пространственного звучания нужен Mac с Apple silicon (M1 или новее)."
        case .sourceProcessChanged:
            "Источник сменил аудиопроцесс."
        case .sourceNotRunning:
            "Звучащее приложение пока не найдено. Запустите воспроизведение музыки."
        case .sourceNotProducingAudio:
            "Аудиопоток источника сейчас не активен. Ожидаю возобновления воспроизведения."
        case .noOutputDevice:
            "В macOS не выбран аудиовыход."
        case .unsupportedTapFormat(let detail):
            "Источник использует неподдерживаемый формат аудио (\(detail))."
        case .rendererFailed(let detail):
            "Аудиорендерер остановился (\(detail)). Перенаправление остановлено."
        case .captureFailed(let detail):
            "Не удалось захватить звук источника (\(detail))."
        case .captureTimedOut:
            "Core Audio не ответил при подключении источника. Проверьте, ожидает ли macOS разрешения на захват системного аудио."
        case .cleanupFailed(let detail):
            "Не удалось полностью освободить перехват звука (\(detail)). Выполнена попытка вернуть прямой вывод."
        }
    }
}

