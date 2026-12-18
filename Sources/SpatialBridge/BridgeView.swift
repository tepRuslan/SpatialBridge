import SwiftUI

struct BridgeView: View {
    @ObservedObject var model: RelayViewModel
    let enterBackground: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable().interpolation(.high).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Spatial Bridge").font(.title2.bold())
                            HStack(spacing: 6) {
                                Circle().fill(model.isRelaying ? Color.green : Color.accentColor).frame(width: 7, height: 7)
                                Text(model.statusText).font(.callout)
                            }
                        }
                    }
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            LabeledContent("Источник", value: model.sourceDetail)
                            Divider()
                            LabeledContent("Выход", value: model.outputDetail)
                        }.padding(8).textSelection(.enabled)
                    }
                    if model.isRelaying {
                        ProgressView(value: Double(model.meterLevel)).tint(.green).accessibilityLabel("Уровень аудио")
                    }
                    if let message = model.message {
                        Label(message.text, systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Включите музыку в любом приложении. Spatial Bridge подхватит её автоматически. Для пространственного стерео выберите AirPods и нужный режим в меню наушников.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Button(action: enterBackground) {
                        Label("Работать в фоне", systemImage: "menubar.rectangle")
                    }.controlSize(.large)
                    Text("Левый клик по значку в строке меню переключает окно и фон. Правый клик открывает меню.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Label("Аудио остаётся в памяти Mac", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, 24).padding(.vertical, 9)
        }.frame(minWidth: 465, minHeight: 385)
    }
}
