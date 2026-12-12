import ApplicationServices
import CoreAudio
import Foundation

/// Leituras AX podem demorar quando outro aplicativo está ocupado. Não bloqueiam a interface.
actor WindowContextService {
    nonisolated struct Reading: Sendable {
        let context: ActivityContext
        let windowID: Int
        let playing: Bool
    }

    @MainActor static var isTrusted: Bool { AXIsProcessTrusted() }

    @MainActor static func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    func read(_ app: ActivityContext, pid: pid_t, includeWindow: Bool, idle: Bool) -> Reading {
        var context = app
        var windowID = Int(pid)
        if includeWindow, !Task.isCancelled, AXIsProcessTrusted() {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.15)
            if let focused = attribute(kAXFocusedWindowAttribute, of: application),
               CFGetTypeID(focused) == AXUIElementGetTypeID() {
                let window = focused as! AXUIElement
                AXUIElementSetMessagingTimeout(window, 0.15)
                // Só os metadados da janela. Sem percorrer elementos filhos, campos ou conteúdo.
                let title = attribute(kAXTitleAttribute, of: window) as? String
                let document = attribute(kAXDocumentAttribute, of: window) ?? attribute(kAXURLAttribute, of: window)
                let address = (document as? URL)?.absoluteString ?? (document as? String)
                context = Self.context(app, title: title, document: address)
                var identity = Hasher()
                identity.combine(pid)
                identity.combine(CFHash(window))
                // Contadores e nomes de arquivos mudam sem trocar a janela.
                // Projeto, domínio e classificação fazem parte da própria amostra.
                windowID = identity.finalize()
            }
        }
        return Reading(context: context, windowID: windowID,
                       playing: idle && !Task.isCancelled && Self.hasActiveOutput(pid: pid))
    }

    private func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
        guard !Task.isCancelled else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    nonisolated static func context(_ app: ActivityContext, title: String?, document: String?) -> ActivityContext {
        var context = ActivityContext(bundleID: app.bundleID, appName: app.appName, windowTitle: title)
        guard let document else { return context }
        if document.hasPrefix("/") {
            context.documentPath = document
        } else if let url = URL(string: document) {
            if url.isFileURL {
                context.documentPath = url.path(percentEncoded: false)
            } else if ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
                context.domain = ActivityDomain.normalized(host)
                if ["github.com", "gitlab.com", "bitbucket.org"].contains(host) {
                    let parts = url.pathComponents.dropFirst()
                    if parts.count >= 2 { context.repository = parts.prefix(2).joined(separator: "/") }
                }
            }
        }
        return context
    }

    /// Consulta apenas o estado da saída do PID em foco. Não abre microfone nem lê amostras de áudio.
    private static func hasActiveOutput(pid: pid_t) -> Bool {
        var processID = pid
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &processID, &size, &process) == noErr,
              process != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningOutput
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }
}
