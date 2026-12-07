import ParkCore
import SwiftUI

private let credentialOptionKeys: Set<String> = ["siteCookieImport", "siteUserAgent", "siteRequestHeaders"]
#if os(iOS)
private let defaultSafariUserAgent =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 17_2_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.2 Mobile/15E148 Safari/604.1"
#else
private let defaultSafariUserAgent =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.2 Safari/605.1.15"
#endif

@MainActor struct SiteSettingsPage: View {
  let session: ProgressSession
  let library: SourceLibrary
  let site: InstalledSite
  let locale: String
  let tr: (String) -> String
  var changed: (() -> Void)? = nil
  var signedIn: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @Environment(\.privacyObscured) private var obscured
  @State private var settings: SiteSettings?
  @State private var state: SiteOptionState?
  @State private var account: SiteAccount?
  @State private var signingIn = false
  @State private var confirmingSignOut = false
  @State private var confirmingClearCookies = false
  @State private var values = [String: String]()
  @State private var editing: PluginOption?
  @State private var draft = ""
  @State private var error: String?
  @State private var notice: String?
  @State private var attempt = 0
  @State private var operation: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button(tr("返回")) {
          if signingIn { signingIn = false; values = [:] }
          else if editing != nil { editing = nil; draft = ""; error = nil }
          else { dismiss() }
        }
        Text(settings?.name ?? site.name ?? site.key).font(.headline).lineLimit(1)
        Spacer()
      }
      .padding(.horizontal)
      .padding(.top, 8)
      if let error {
        Text(tr(error)).foregroundStyle(.red).font(.callout).padding(.horizontal)
        if settings == nil { Button(tr("重试")) { attempt += 1 }.padding(.horizontal) }
      }
      if let notice {
        Text(tr(notice)).foregroundStyle(.secondary).font(.callout).padding(.horizontal)
      }
      if let settings {
        if signingIn, let form = settings.login { login(form, settings) }
        else if let editing { editor(editing, settings) }
        else { overview(settings) }
      } else if error == nil { ProgressView().padding() }
      if operation != nil { ProgressView().padding() }
    }
    .padding(.bottom)
    .disabled(operation != nil)
    .interactiveDismissDisabled(operation != nil)
    #if os(macOS)
    .frame(minWidth: 460, idealWidth: 540, minHeight: 380, idealHeight: 480)
    #endif
    .opacity(obscured ? 0 : 1).accessibilityHidden(obscured)
    .task(id: attempt) {
      do {
        let result = try await session.siteSettings(library, source: site.key, locale: locale)
        try Task.checkCancellation()
        settings = result; state = result.state; account = result.account; error = nil
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }.onDisappear {
      operation?.cancel(); operation = nil; values = [:]; draft = ""
    }.alert(tr("退出登录"), isPresented: $confirmingSignOut) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("确定"), role: .destructive) {
        perform {
          try await session.signOut(library, source: site.key)
          account = nil; changed?()
        }
      }
    }.alert(tr("清除本站 Cookie？"), isPresented: $confirmingClearCookies) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("清除"), role: .destructive) {
        perform {
          try await session.clearCookies(library, source: site.key)
          let refreshed = try await session.siteSettings(library, source: site.key, locale: locale)
          settings = refreshed; state = refreshed.state; account = refreshed.account
          notice = "已清除本站 Cookie"
          changed?()
        }
      }
    } message: {
      Text(tr("将同时清理核心 Cookie 分区与内置浏览器验证缓存。"))
    }
  }

  private func overview(_ settings: SiteSettings) -> some View {
    let credentialOptions = settings.options.filter { credentialOptionKeys.contains($0.key) }
    let pluginOptions = settings.options.filter { !credentialOptionKeys.contains($0.key) }
    return List {
      if let form = settings.login {
        Section(header: Text(tr("站点账号"))) {
          if let account, account.loggedIn {
            Text(account.name.isEmpty ? tr("已登录") : account.name)
            Button(tr("退出登录")) { confirmingSignOut = true }
          } else if !(form.fields ?? []).isEmpty {
            Button(tr("登录")) { error = nil; notice = nil; values = [:]; signingIn = true }
          }
        }
      }
      if !credentialOptions.isEmpty {
        Section(
          header: Text(tr("风控与手动请求凭据")),
          footer: Text(tr("若内置验证卡在 Cloudflare，可在 Safari 通过验证后复制 Cookie 与 User-Agent 导入，抓站与视频播放请求将自动携带。"))
        ) {
          ForEach(credentialOptions) { option in
            let label = settings.localized(option.label ?? option.key)
            let value = state?.values[option.key] ?? option.defaultValue
            Button {
              error = nil
              notice = nil
              draft = option.key == "siteCookieImport" || option.isPrivate ? "" : value?.fieldText ?? ""
              editing = option
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text(label)
                if option.isPrivate {
                  Text(state?.configured.contains(option.key) == true ? tr("已配置") : tr("未设置"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if let text = value?.fieldText, !text.isEmpty {
                  Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                  Text(tr("未设置")).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
          Button(tr("清除本站 Cookie"), role: .destructive) {
            confirmingClearCookies = true
          }
        }
      }
      if !pluginOptions.isEmpty {
        Section(header: Text(tr("站点设置"))) {
          ForEach(pluginOptions) { option in
            let label = settings.localized(option.label ?? option.key)
            let value = state?.values[option.key] ?? option.defaultValue
            if option.type == "switch" {
              Toggle(label, isOn: Binding(get: { value == .flag(true) }, set: { save(option, .flag($0)) }))
                .disabled(option.key == "managedAccount" && settings.login?.managedAccount == true)
            } else {
              Button {
                error = nil; notice = nil; draft = option.isPrivate ? "" : value?.fieldText ?? ""; editing = option
              } label: {
                VStack(alignment: .leading) {
                  Text(label)
                  if option.isPrivate {
                    Text(state?.configured.contains(option.key) == true ? "••••••" : tr("未设置")).font(.caption)
                  } else if let choice = option.values?.first(where: { $0.value == value }) {
                    Text(settings.localized(choice.label)).font(.caption)
                  } else if let text = value?.fieldText, !text.isEmpty { Text(text).font(.caption) }
                }
              }
            }
          }
        }
      }
    }
  }

  private func login(_ form: SiteLoginForm, _ settings: SiteSettings) -> some View {
    Form {
      if let hint = form.hint, !hint.isEmpty { Text(settings.localized(hint)) }
      ForEach(form.fields ?? []) { field in
        let binding = Binding<String>(get: { values[field.key] ?? "" }, set: { values[field.key] = $0 })
        let name = settings.localized(field.label ?? field.key)
        if field.secret == true || ["cookies","session"].contains(form.type ?? "") {
          SecureField(name, text: binding)
        } else { TextField(name, text: binding) }
      }
      Button(settings.localized(form.title ?? "登录")) {
        guard form.accepts(values) else { return }
        let submitted = values
        values = [:]
        perform {
          let result = try await session.signIn(library, source: site.key, values: submitted)
          account = result; signingIn = false
          if result.loggedIn { changed?(); signedIn?() }
        }
      }.disabled(!form.accepts(values))
    }
  }

  @ViewBuilder
  private func editor(_ option: PluginOption, _ settings: SiteSettings) -> some View {
    let title = settings.localized(option.label ?? option.key)
    Form {
      if option.type == "select" {
        Section(header: Text(title)) {
          ForEach(option.values ?? [], id: \.value) { choice in
            Button(settings.localized(choice.label)) { save(option, choice.value) }
          }
        }
      } else if credentialOptionKeys.contains(option.key) {
        Section(header: Text(title)) {
          TextEditor(text: $draft)
            .font(.system(.callout, design: .monospaced))
            .frame(minHeight: 130)
            .disableAutocorrection(true)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
          if option.key == "siteUserAgent" {
            Text(tr("留空将清空自定义 User-Agent；建议与 Safari 导出 Cookie 时使用的 UA 保持一致。"))
              .font(.caption).foregroundStyle(.secondary)
            Button(tr("填入当前设备 Safari UA")) { draft = defaultSafariUserAgent }
            Button(tr("清空 User-Agent"), role: .destructive) { save(option, .text("")) }
          } else if option.key == "siteCookieImport" {
            Text(tr("粘贴完整 Cookie 字符串（例如 cf_clearance=xxx; PHPSESSID=yyy），支持含 Cookie: 前缀或末尾分号。"))
              .font(.caption).foregroundStyle(.secondary)
          } else if option.key == "siteRequestHeaders" {
            Text(tr("支持 JSON（{\"Referer\": \"https://...\"}）或逐行 Header: Value 格式；请勿在此填写 Cookie 或 User-Agent。"))
              .font(.caption).foregroundStyle(.secondary)
            Button(tr("清空自定义请求头"), role: .destructive) { save(option, .text("")) }
          }
          Button(tr("保存")) {
            if option.key == "siteRequestHeaders" {
              switch normalizeHeadersInput(draft) {
              case .success(let json): save(option, .text(json))
              case .failure(let msg): error = msg.message
              }
            } else if option.key == "siteCookieImport" {
              let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !trimmed.isEmpty else { error = "请粘贴 Cookie 内容，或点击「清除本站 Cookie」"; return }
              save(option, .text(trimmed))
            } else {
              save(option, .text(draft.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
          }
        }
      } else {
        if option.isPrivate { SecureField(title, text: $draft) }
        else { TextField(title, text: $draft) }
        Button(tr("保存")) {
          if option.type == "number" {
            guard let n = Decimal(string: draft, locale: Locale(identifier: "en_US_POSIX")) else { error = "保存失败，请重试"; return }
            save(option, .number(n))
          } else { save(option, .text(draft)) }
        }
      }
    }
  }

  private func save(_ option: PluginOption, _ value: PluginOptionValue) {
    perform {
      state = try await session.changeSiteOption(library, source: site.key, key: option.key, value: value)
      editing = nil; draft = ""; notice = "已保存"; changed?()
    }
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    guard operation == nil else { return }
    error = nil
    operation = Task {
      defer { operation = nil }
      do { try await action() }
      catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }
  }
}

private struct HeaderValidationError: Error { let message: String }

private func normalizeHeadersInput(_ raw: String) -> Result<String, HeaderValidationError> {
  let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  if trimmed.isEmpty { return .success("") }
  if trimmed.hasPrefix("{") {
    guard let data = trimmed.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    else { return .failure(HeaderValidationError(message: "请求头 JSON 格式无效，请检查引号与逗号")) }
    for key in object.keys {
      let lower = key.lowercased()
      if lower == "cookie" || lower == "user-agent" {
        return .failure(HeaderValidationError(message: "Cookie 与 User-Agent 请使用各自的专用配置项"))
      }
    }
    return .success(trimmed)
  }
  var parsed: [String: String] = [:]
  for line in trimmed.components(separatedBy: .newlines) {
    let entry = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if entry.isEmpty { continue }
    guard let colon = entry.firstIndex(of: ":") else {
      return .failure(HeaderValidationError(message: "每行需为「Header: Value」格式或有效 JSON 对象"))
    }
    let name = String(entry[..<colon]).trimmingCharacters(in: .whitespaces)
    let value = String(entry[entry.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, !value.isEmpty else {
      return .failure(HeaderValidationError(message: "请求头名称或值不能为空"))
    }
    let lower = name.lowercased()
    if lower == "cookie" || lower == "user-agent" {
      return .failure(HeaderValidationError(message: "Cookie 与 User-Agent 请使用各自的专用配置项"))
    }
    parsed[name] = value
  }
  guard let data = try? JSONSerialization.data(withJSONObject: parsed, options: [.sortedKeys]),
        let json = String(data: data, encoding: .utf8)
  else { return .failure(HeaderValidationError(message: "保存失败，请重试")) }
  return .success(json)
}

private extension PluginOption {
  var isPrivate: Bool { secret == true || type == "password" }
}
private extension PluginOptionValue {
  var fieldText: String? {
    switch self {
    case .text(let v): return v
    case .number(let v): return NSDecimalNumber(decimal: v).stringValue
    case .flag, .list, .none: return nil
    }
  }
}
