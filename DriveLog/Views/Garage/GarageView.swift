import SwiftUI
import SwiftData

/// 「车辆 / 设置」Tab
struct GarageView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Vehicle.createdAt) private var vehicles: [Vehicle]
    @Query private var trips: [Trip]
    @Query private var fuelEntries: [FuelEntry]
    @Query private var expenses: [Expense]
    @AppStorage(AppSettings.currentVehicleKey) private var currentVehicleIDString: String = ""
    @AppStorage(AppSettings.currencyKey) private var currencyCode: String = AppSettings.defaultCurrency
    @AppStorage(AppSettings.autoDetectKey) private var autoDetectDriving: Bool = true
    @ObservedObject private var recorder = TripRecorder.shared

    @State private var showAddVehicle = false
    @State private var vehiclePendingDelete: Vehicle?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        ForEach(vehicles) { vehicle in
                            NavigationLink {
                                VehicleDetailView(vehicle: vehicle)
                            } label: {
                                VehicleRow(vehicle: vehicle,
                                           isCurrent: vehicle.id.uuidString == currentVehicleIDString,
                                           odometer: OdometerService.estimate(vehicle: vehicle, trips: trips, fuel: fuelEntries, expenses: expenses))
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    vehiclePendingDelete = vehicle
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    currentVehicleIDString = vehicle.id.uuidString
                                } label: {
                                    Label("设为当前", systemImage: "checkmark.circle")
                                }
                                .tint(.green)
                            }
                        }
                        Button {
                            showAddVehicle = true
                        } label: {
                            Label("添加车辆", systemImage: "plus.circle")
                        }
                        .tint(Color.primary)
                    } header: {
                        Text("车辆")
                            .settingsHeader()
                    } footer: {
                        Text("左滑删除，右滑设为当前车辆。新行程会自动归到当前车辆。")
                    }

                    Section {
                        Toggle(isOn: $autoDetectDriving) {
                            Label("自动检测驾驶", systemImage: "car")
                        }
                        .onChange(of: autoDetectDriving) { _, _ in
                            TripRecorder.shared.updateAutoDetection()
                        }
                        NavigationLink {
                            ShortcutGuideView()
                        } label: {
                            Label("快捷指令自动化设置步骤", systemImage: "wand.and.stars")
                        }
                        NavigationLink {
                            PermissionStatusView()
                        } label: {
                            HStack {
                                Label("定位与通知权限", systemImage: "location")
                                Spacer()
                                Text(recorder.hasFullBackgroundPermission ? "正常" : "需要处理")
                                    .foregroundStyle(recorder.hasFullBackgroundPermission ? Color.secondary : Color.orange)
                            }
                        }
                    } header: {
                        Text("自动记录")
                            .settingsHeader()
                    } footer: {
                        Text("自动检测驾驶：忘了点开始、也没连 CarPlay 时，车速持续超过约 20 km/h 会自动开始记录，停车超过 5 分钟自动结束保存。已经在记录时不会重复开始。需要定位权限为「始终」。")
                    }

                    SettingsSection("数据") {
                        NavigationLink {
                            ExpenseCategoryManagerView()
                        } label: {
                            Label("费用分类", systemImage: "square.grid.2x2")
                        }
                        NavigationLink {
                            MaintenanceListView()
                        } label: {
                            Label("保养提醒", systemImage: "bell")
                        }
                        NavigationLink {
                            ExportCenterView()
                        } label: {
                            Label("导出 CSV", systemImage: "tablecells")
                        }
                        NavigationLink {
                            BackupView()
                        } label: {
                            Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                        }
                    }

                    SettingsSection("通用") {
                        Picker(selection: $currencyCode) {
                            ForEach(AppSettings.currencies) { option in
                                Text("\(option.name) \(option.code)").tag(option.code)
                            }
                        } label: {
                            Label("货币", systemImage: "dollarsign.circle")
                        }
                        .tint(Color.secondary)
                        NavigationLink {
                            AppIconPickerView()
                        } label: {
                            Label("更换图标", systemImage: "app")
                        }
                    }

                    SettingsSection("关于") {
                        HStack {
                            Label("版本", systemImage: "info.circle")
                            Spacer()
                            Text(appVersion)
                                .foregroundStyle(.secondary)
                        }
                        Text("数据只保存在本机。侧载的 App 一旦删除，数据会一起丢失，请定期在「备份与恢复」里导出备份，并存到 iCloud 云盘等其他位置。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Theme.rowFill)
            }
            .settingsList()
            .tabSwitchEffect(.garage)
            .appBackground()
            .navigationTitle("车辆与设置")
            .pageHeader("车辆与设置")
            .sheet(isPresented: $showAddVehicle) {
                VehicleEditView(vehicle: nil)
            }
            .confirmationDialog(
                "删除「\(vehiclePendingDelete?.displayName ?? "")」？",
                isPresented: Binding(
                    get: { vehiclePendingDelete != nil },
                    set: { if !$0 { vehiclePendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除车辆及其所有记录", role: .destructive) {
                    if let vehicle = vehiclePendingDelete {
                        VehicleService.delete(vehicle, context: context)
                        currentVehicleIDString = AppSettings.currentVehicleID?.uuidString ?? ""
                    }
                    vehiclePendingDelete = nil
                }
                Button("取消", role: .cancel) {
                    vehiclePendingDelete = nil
                }
            } message: {
                Text("这辆车的所有行程、加油、费用和保养提醒都会被删除，无法撤销。")
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

struct VehicleRow: View {
    let vehicle: Vehicle
    let isCurrent: Bool
    let odometer: Double

    var body: some View {
        HStack(spacing: 12) {
            VehicleAvatar(photoData: vehicle.photoData, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(vehicle.displayName)
                        .font(.headline)
                    if isCurrent {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.seal.fill")
                            Text("当前")
                        }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.altitude)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.altitude.opacity(0.14)))
                    }
                }
                let subtitle = [vehicle.subtitle, vehicle.plate].filter { !$0.isEmpty }.joined(separator: " · ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("估算里程 \(Fmt.odometer(odometer))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
