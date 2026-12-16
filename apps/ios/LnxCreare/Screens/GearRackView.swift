import SwiftUI

/// Mac / iPad / iPhone 共通の Gear カタログ & 1U→2U インライン展開 Rack ビュー（spec 05 / design 07）
struct GearRackView: View {
    var onClose: (() -> Void)?
    private var langSettings: LanguageSettings { .shared }
    @State private var selectedProfileName = "default"
    @State private var expandedGearIDs: Set<String> = ["fgdp"]

    private var lang: AppLanguage { langSettings.language }

    private var currentProfile: RackProfileSpec {
        RackPresets.example.profile(named: selectedProfileName)
            ?? RackPresets.example.profiles[0]
    }

    private var unmountedCatalogEntries: [GearCatalogEntry] {
        let mounted = Set(currentProfile.slots.map(\.gearID))
        return GearCatalog.entries.filter { !mounted.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gear & Rack")
                        .font(.title2.weight(.semibold))
                    Text(L10n.gearRackSubtitle(lang))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Rack Profile", selection: $selectedProfileName) {
                    ForEach(RackPresets.example.profiles) { prof in
                        Text("\(prof.name) (\(prof.slots.count)U)").tag(prof.name)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)
                if let onClose {
                    Button(L10n.closeButton(lang)) { onClose() }
                        .accessibilityIdentifier("gearRack.close")
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.gearInRackCount(currentProfile.slots.count, in: lang))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    LazyVStack(spacing: 8) {
                        ForEach(Array(currentProfile.slots.enumerated()), id: \.element.id) { idx, slot in
                            rackSlotCard(slot: slot, slotIndex: idx + 1)
                        }
                    }

                    if !unmountedCatalogEntries.isEmpty {
                        Divider()
                        Text(
                            L10n.tr(
                                lang,
                                en: "Built-in Auto-Identify Catalog (\(unmountedCatalogEntries.count) more models)",
                                ja: "自動認識カタログ収録モデル（他 \(unmountedCatalogEntries.count) 機種 — 接続時に自動マウント）",
                                de: "Integrierter Auto-Identify-Katalog (\(unmountedCatalogEntries.count) weitere Modelle)"
                            )
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                        LazyVStack(spacing: 6) {
                            ForEach(unmountedCatalogEntries) { entry in
                                catalogReferenceRow(entry)
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 700, minHeight: 540)
        #endif
    }

    private func rackSlotCard(slot: RackSlotSpec, slotIndex: Int) -> some View {
        let entry = GearCatalog.entry(for: slot.gearID)
        let isExpanded = expandedGearIDs.contains(slot.gearID)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedGearIDs.remove(slot.gearID)
                    } else {
                        expandedGearIDs.insert(slot.gearID)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(String(format: "%02dU", slotIndex))
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)

                    Circle()
                        .fill(slot.assignedTo != nil ? Color.green : Color.cyan)
                        .frame(width: 8, height: 8)

                    HStack(spacing: 6) {
                        if let maker = entry?.maker {
                            Text(maker)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(entry?.model ?? slot.gearID)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    if let kind = entry?.kind {
                        Text(GearCatalog.kindDisplayName(kind, in: lang))
                            .font(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }

                    Spacer()

                    Text(slot.assignedTo ?? "Off")
                        .font(.caption.monospaced().weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (slot.assignedTo != nil ? Color.accentColor : Color.secondary)
                                .opacity(0.22),
                            in: Capsule()
                        )

                    Icon.view(.caretRight, size: 12)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded, let entry {
                Divider().overlay(Color.white.opacity(0.08))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach(entry.capabilities, id: \.self) { cap in
                            Text(cap)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                        Spacer()
                        Text("\(Int(entry.widthMM))×\(Int(entry.depthMM))×\(Int(entry.heightMM)) mm")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(L10n.model3DBadge(has3D: entry.hasModel3D, in: lang))
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                (entry.hasModel3D ? Color.accentColor : Color.secondary).opacity(0.2),
                                in: Capsule()
                            )
                    }
                    Text(
                        L10n.tr(
                            lang,
                            en: "Plug & Identify mounts this unit automatically via USB VID:PID / MIDI-CI.",
                            ja: "USB 接続時に VID:PID / MIDI-CI から型番を自動特定して Main Rack にマウントします。",
                            de: "Plug & Identify erkennt dieses Modell beim Anschließen automatisch per USB VID:PID / MIDI-CI."
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(
            (isExpanded ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isExpanded ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func catalogReferenceRow(_ entry: GearCatalogEntry) -> some View {
        HStack(spacing: 10) {
            Text(entry.maker)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(entry.model)
                .font(.callout.weight(.medium))
            Text(GearCatalog.kindDisplayName(entry.kind, in: lang))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(Int(entry.widthMM))×\(Int(entry.depthMM))×\(Int(entry.heightMM)) mm")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }
}
