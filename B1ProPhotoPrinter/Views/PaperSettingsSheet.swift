import SwiftUI

struct PaperSettingsSheet: View {
    @ObservedObject var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss

    private var customWidthBinding: Binding<Double> {
        Binding(
            get: { settings.paperConfig.customWidthMm },
            set: { newValue in
                settings.paperConfig.customWidthMm = min(
                    max(newValue, B1ProSpecs.minWidthMm),
                    B1ProSpecs.maxWidthMm
                )
            }
        )
    }

    private var customHeightBinding: Binding<Double> {
        Binding(
            get: { settings.paperConfig.customHeightMm },
            set: { newValue in
                settings.paperConfig.customHeightMm = min(
                    max(newValue, B1ProSpecs.minHeightMm),
                    B1ProSpecs.maxHeightMm
                )
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(LabelPaperPreset.allCases) { preset in
                        Button {
                            settings.paperConfig.preset = preset
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.displayName)
                                        .foregroundStyle(.primary)
                                    if preset != .custom {
                                        let previewConfig = LabelPaperConfig(preset: preset)
                                        Text("\(previewConfig.widthPx) × \(previewConfig.heightPx) px（300 dpi）")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if settings.paperConfig.preset == preset {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("紙張尺寸預設")
                } footer: {
                    Text("B1 Pro 印字頭寬度上限為 50 mm（576 px @ 300 dpi）。")
                }

                if settings.paperConfig.preset == .custom {
                    Section("自訂尺寸（公釐）") {
                        HStack {
                            Text("寬度 (mm)")
                            Spacer()
                            TextField(
                                "寬度",
                                value: customWidthBinding,
                                format: .number.precision(.fractionLength(0...1))
                            )
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72)
                            Stepper("", value: customWidthBinding, in: B1ProSpecs.minWidthMm...B1ProSpecs.maxWidthMm, step: 1)
                                .labelsHidden()
                        }

                        HStack {
                            Text("高度 (mm)")
                            Spacer()
                            TextField(
                                "高度",
                                value: customHeightBinding,
                                format: .number.precision(.fractionLength(0...1))
                            )
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72)
                            Stepper("", value: customHeightBinding, in: B1ProSpecs.minHeightMm...B1ProSpecs.maxHeightMm, step: 1)
                                .labelsHidden()
                        }

                        LabeledContent("換算像素（300 dpi）") {
                            Text("\(settings.paperConfig.widthPx) × \(settings.paperConfig.heightPx) px")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("目前輸出解析度") {
                        LabeledContent("實際列印尺寸") {
                            Text("\(Int(settings.paperConfig.widthMm.rounded())) × \(Int(settings.paperConfig.heightMm.rounded())) mm")
                                .monospacedDigit()
                        }
                        LabeledContent("換算像素（300 dpi）") {
                            Text("\(settings.paperConfig.widthPx) × \(settings.paperConfig.heightPx) px")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Picker("紙張類型", selection: $settings.paperConfig.labelType) {
                        ForEach(NiimbotLabelType.allCases) { type in
                            Text(type.displayName).tag(type)
                        }
                    }

                    Toggle("連線時自動套用 RFID 紙張類型", isOn: $settings.paperConfig.autoApplyRfidLabelType)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("列印影像模式")
                            .font(.subheadline)
                        Picker("列印影像模式", selection: $settings.paperConfig.renderMode) {
                            Text("黑白抖色").tag(PrintRenderMode.ditheredMono)
                            Text("16 階灰階").tag(PrintRenderMode.grayscale16)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    Toggle("去摩爾紋（抗網格干擾）", isOn: $settings.paperConfig.antiMoireEnabled)
                } header: {
                    Text("紙張與影像模式")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            settings.paperConfig.renderMode == .ditheredMono
                            ? "黑白抖色（0x84/0x85 協定）：相容性最高，適合清晰輪廓與高反差照片。"
                            : "16 階灰階（0x8D 協定）：保留連續灰階漸層，適合人像、超音波與柔光照片。"
                        )
                        Text("若出紙時多吐出一張空白紙，請調整紙張高度預設，或切換「紙張類型」（例如改為「穿孔／摺線相片紙」或「連續紙」）。")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("列印濃度（加熱強度）")
                            Spacer()
                            Text("\(settings.paperConfig.clampedDensity) / 5")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Picker("列印濃度", selection: $settings.paperConfig.density) {
                            ForEach(1...5, id: \.self) { level in
                                Text("\(level)").tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("上下偏移（垂直對位）")
                            Spacer()
                            Text(formattedOffset(settings.paperConfig.clampedOffsetYPx))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if settings.paperConfig.offsetYPx != 0 {
                                Button("歸零") {
                                    settings.paperConfig.offsetYPx = 0
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                            }
                        }
                        HStack(spacing: 12) {
                            Text("-120")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { Double(settings.paperConfig.offsetYPx) },
                                    set: { settings.paperConfig.offsetYPx = Int($0.rounded()) }
                                ),
                                in: -120...180,
                                step: 6
                            )
                            Text("+180")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Stepper(
                                "",
                                value: $settings.paperConfig.offsetYPx,
                                in: -120...180,
                                step: 6
                            )
                            .labelsHidden()
                        }
                        Text("預設上方定位補白 \(settings.paperConfig.preset.topRegistrationPaddingPx) px，微調 \(formattedOffset(settings.paperConfig.clampedOffsetYPx))（合計 \(settings.paperConfig.effectiveTopOffsetPx) px）")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("硬體對位與加熱參數")
                } footer: {
                    Text("若列印位置整體偏上或偏下，可調整上下偏移（-120 至 +180 px，每階 6 px 約 0.5 mm）。")
                }

                Section {
                    Button("恢復預設值", role: .destructive) {
                        settings.paperConfig = LabelPaperConfig()
                    }
                }
            }
            .navigationTitle("紙張與列印設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func formattedOffset(_ value: Int) -> String {
        if value > 0 {
            return "+\(value) px"
        }
        return "\(value) px"
    }
}
