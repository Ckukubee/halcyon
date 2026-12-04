import S3Core
import SwiftUI

struct ConnectionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var workspaceManager: WorkspaceManager

    let existingConnection: ConnectionProfile?
    var initialFolderId: UUID? = nil

    @State private var selectedPreset: S3ProviderPreset = .custom
    @State private var name: String = ""
    @State private var endpoint: String = "http://127.0.0.1:9000"
    @State private var region: String = "us-east-1"
    @State private var accessKey: String = ""
    @State private var secretKey: String = ""
    @State private var sessionToken: String = ""
    @State private var showSecret: Bool = false
    @State private var defaultBucket: String = ""
    @State private var defaultPrefix: String = ""
    @State private var forcePathStyle: Bool = true
    @State private var allowInsecureSSL: Bool = false
    @State private var selectedFolderId: UUID? = nil

    @State private var isInitializingForm: Bool = true
    @State private var isTesting: Bool = false
    @State private var testStatusMessage: String? = nil
    @State private var testSucceeded: Bool = false
    @State private var saveErrorMessage: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingConnection == nil ? "新建 S3 连接" : "编辑 S3 连接")
                    .font(theme.font(.heading))
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            Form {
                Section("云服务商与基本信息") {
                    Picker("云服务商预设", selection: $selectedPreset) {
                        ForEach(S3ProviderPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    TextField("连接名称", text: $name, prompt: Text("例如：AWS 生产 / 阿里云 OSS"))
                    TextField("Endpoint URL", text: $endpoint, prompt: Text("https://s3.us-east-1.amazonaws.com"))
                    TextField("Region", text: $region, prompt: Text("us-east-1 / auto / oss-cn-hangzhou"))

                    if let warning = ConnectionProfile.detectBucketPrefixedEndpointWarning(
                        endpoint: endpoint,
                        bucket: defaultBucket,
                        forcePathStyle: forcePathStyle
                    ) {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(warning)
                                .font(theme.font(.caption))
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text(selectedPreset.usageHint)
                            .font(theme.font(.caption))
                            .foregroundStyle(.secondary)
                    }

                    if !connectionStore.folders.isEmpty {
                        Picker("所属文件夹", selection: $selectedFolderId) {
                            Text("未分组（顶层）").tag(UUID?.none)
                            ForEach(connectionStore.folders) { folder in
                                Text(folder.name).tag(Optional(folder.id))
                            }
                        }
                    }
                }

                Section("访问凭证 (AK / SK / STS)") {
                    TextField("Access Key", text: $accessKey)
                    HStack {
                        if showSecret {
                            TextField("Secret Key", text: $secretKey)
                        } else {
                            SecureField("Secret Key", text: $secretKey)
                        }
                        Button {
                            showSecret.toggle()
                        } label: {
                            Image(systemName: showSecret ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(showSecret ? "隐藏密钥" : "显示密钥")
                    }
                    if showSecret {
                        TextField("Session Token (STS，选填)", text: $sessionToken, prompt: Text("仅使用临时 STS 凭证时填写"))
                    } else {
                        SecureField("Session Token (STS，选填)", text: $sessionToken, prompt: Text("仅使用临时 STS 凭证时填写"))
                    }
                }

                Section("权限兼容与初始路径（选填）") {
                    TextField("默认 Bucket", text: $defaultBucket, prompt: Text("留空则自动列举全部 Bucket"))
                    TextField("初始路径前缀", text: $defaultPrefix, prompt: Text("例如：project-a/logs/"))
                    Text("若子账号 AK/SK 无 ListBuckets 全局权限，填写默认 Bucket 后可直接跳过列桶步骤进入指定目录。")
                        .font(theme.font(.caption))
                        .foregroundStyle(.secondary)
                }

                Section("协议与 TLS 选项") {
                    Toggle("强制 Path-Style 访问模式（MinIO / Ceph / SeaweedFS 建议开启，公有云建议关闭）", isOn: $forcePathStyle)
                    Toggle("允许自签名 HTTPS 证书（跳过 SSL 校验）", isOn: $allowInsecureSSL)
                }

                if let testStatusMessage {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(testSucceeded ? .green : .red)
                            Text(testStatusMessage)
                                .font(theme.font(.caption))
                                .foregroundStyle(testSucceeded ? Color.primary : Color.red)
                                .textSelection(.enabled)
                        }
                    }
                }

                if let saveErrorMessage {
                    Section {
                        Text(saveErrorMessage)
                            .font(theme.font(.caption))
                            .foregroundStyle(.red)
                    }
                }
            }
            .font(theme.font(.body))
            .formStyle(.grouped)

            Divider()

            HStack {
                Button {
                    runConnectionTest()
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isTesting ? "测试中..." : "测试连接")
                    }
                }
                .disabled(isTesting || !isFormValid)

                Spacer()

                Button("取消") { dismiss() }

                Button("保存") {
                    saveConnection()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isFormValid)
                .keyboardShortcut(.defaultAction)
            }
            .font(theme.font(.control))
            .padding()
        }
        .frame(width: min(740, theme.scaled(580)), height: min(860, theme.scaled(700)))
        .onChange(of: selectedPreset) { _, newPreset in
            guard !isInitializingForm else { return }
            endpoint = newPreset.defaultEndpoint
            region = newPreset.defaultRegion
            forcePathStyle = newPreset.defaultForcePathStyle
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && newPreset != .custom {
                name = newPreset.displayName
            }
        }
        .onChange(of: endpoint) { _, newEndpoint in
            guard !isInitializingForm else { return }
            if let inferredRegion = ConnectionProfile.inferRegion(fromEndpoint: newEndpoint) {
                region = inferredRegion
            }
        }
        .onAppear {
            if let existing = existingConnection {
                name = existing.name
                endpoint = existing.endpoint
                region = existing.region
                accessKey = existing.accessKey
                secretKey = connectionStore.secretKey(for: existing.id)
                sessionToken = connectionStore.sessionToken(for: existing.id)
                defaultBucket = existing.defaultBucket
                defaultPrefix = existing.defaultPrefix
                forcePathStyle = existing.forcePathStyle
                allowInsecureSSL = existing.allowInsecureSSL
                selectedFolderId = existing.folderId
                selectedPreset = ConnectionProfile.inferProviderPreset(endpoint: existing.endpoint)
            } else {
                selectedFolderId = initialFolderId
                selectedPreset = .custom
            }
            DispatchQueue.main.async {
                isInitializingForm = false
            }
        }
    }

    private var isFormValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !accessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !secretKey.isEmpty
    }

    private func buildDraftProfile() -> ConnectionProfile {
        ConnectionProfile(
            id: existingConnection?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            endpoint: endpoint,
            region: region,
            accessKey: accessKey,
            defaultBucket: defaultBucket,
            defaultPrefix: defaultPrefix,
            customBuckets: existingConnection?.customBuckets ?? [],
            forcePathStyle: forcePathStyle,
            allowInsecureSSL: allowInsecureSSL,
            folderId: selectedFolderId,
            createdAt: existingConnection?.createdAt ?? Date()
        )
    }

    private func runConnectionTest() {
        isTesting = true
        testStatusMessage = nil
        let draft = buildDraftProfile()
        let service = S3Service(connection: draft, secretKey: secretKey, sessionToken: sessionToken)
        Task {
            do {
                let message = try await service.testConnection()
                testSucceeded = true
                testStatusMessage = message
            } catch {
                testSucceeded = false
                testStatusMessage = error.localizedDescription
            }
            isTesting = false
        }
    }

    private func saveConnection() {
        let profile = buildDraftProfile()
        let isNew = (existingConnection == nil)
        do {
            try connectionStore.saveConnection(profile, secretKey: secretKey, sessionToken: sessionToken)
            if isNew {
                workspaceManager.openConnectionInNewTab(profile)
            } else {
                workspaceManager.syncUpdatedConnection(profile)
            }
            dismiss()
        } catch {
            saveErrorMessage = "保存失败: \(error.localizedDescription)"
        }
    }
}
