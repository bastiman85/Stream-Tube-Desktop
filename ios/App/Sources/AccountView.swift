import SwiftUI

/// Sign in and out (Android `ui/screens/account/AccountScreen.kt`). Signed out it goes
/// straight to the code sign-in, the one way the iOS prototype has.
struct AccountScreen: View {
    @EnvironmentObject private var account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false

    var body: some View {
        ScrollView {
            if let info = account.info {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 16) {
                        Avatar(url: info.avatar ?? "", size: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.name).font(.titleLarge).foregroundStyle(Theme.text).lineLimit(1)
                            if let handle = info.handle {
                                Text(handle).font(.system(size: 14)).foregroundStyle(Theme.text2).lineLimit(1)
                            }
                        }
                    }
                    SessionRow(icon: "tv", title: "TV sign-in", summary: "Connected · your home feed, subscriptions and playlists")
                    PrivacyNote()
                    Button { confirmSignOut = true } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.labelLarge)
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.top, 4)
                }
                .padding(20)
            } else {
                CodeSignIn(onApproved: { dismiss() })
            }
        }
        .background(Theme.bg)
        .alert("Sign out?", isPresented: $confirmSignOut) {
            Button("Sign out", role: .destructive) { account.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Stream Tube forgets your account on this device.")
        }
    }
}

private struct SessionRow: View {
    let icon: String
    let title: String
    let summary: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Theme.text2).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                Text(summary).font(.bodySmall).foregroundStyle(Theme.text2)
            }
        }
    }
}

private struct PrivacyNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock").font(.system(size: 18)).foregroundStyle(Theme.text2)
            Text("You type your password only on Google's own page; Stream Tube never sees it. What it keeps stays in this device's Keychain, is never backed up, and is only sent to YouTube and Google over HTTPS.")
                .font(.bodySmall)
                .foregroundStyle(Theme.text2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// `CodeSignIn`: a code to approve at youtube.com/activate, polled at the interval
/// Google asks for until it is approved, refused or expired.
struct CodeSignIn: View {
    var onApproved: () -> Void
    @EnvironmentObject private var account: Account
    @Environment(\.openURL) private var openURL
    @State private var code: DeviceCode?
    @State private var attempt = 0
    @State private var error: String?
    @State private var left: Double = 1
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Sign in with a code").font(.system(size: 24)).foregroundStyle(Theme.text)
            Text("On your phone or computer, go to youtube.com/activate, sign in, and enter this code:")
                .font(.system(size: 14))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            Group {
                if let code {
                    Text(code.user_code)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 28).padding(.vertical, 18)
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.divider, lineWidth: 1))
                        .onTapGesture { copy(code) }
                        .accessibilityIdentifier("signInCode")
                } else if error == nil {
                    ProgressView().frame(height: 74)
                }
            }
            .padding(.top, 24)

            if code != nil {
                ProgressView(value: left).tint(Theme.accent).frame(width: 180).padding(.top, 12)
            }

            VStack(spacing: 10) {
                Button {
                    guard let code, let url = URL(string: code.verification_url) else { return }
                    copy(code)
                    openURL(url)
                } label: {
                    Label("Open youtube.com/activate", systemImage: "arrow.up.right.square")
                        .font(.labelLarge)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Theme.accent, in: Capsule())
                }
                Button { if let code { copy(code) } } label: {
                    Label(copied ? "Code copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.labelLarge)
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .overlay(Capsule().stroke(Theme.divider, lineWidth: 1))
                }
            }
            .disabled(code == nil)
            .padding(.top, 24)

            Group {
                if let error {
                    Text(error).font(.system(size: 14)).foregroundStyle(Theme.accent).multilineTextAlignment(.center)
                    Button("Get a new code") { attempt += 1 }.font(.labelLarge).padding(.top, 8)
                } else if code != nil {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for you to approve…").font(.system(size: 14)).foregroundStyle(Theme.text2)
                    }
                }
            }
            .padding(.top, 24)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .task(id: attempt) { await run() }
    }

    private func copy(_ code: DeviceCode) {
        // the code is useless without the user's approval, so the pasteboard is fine for it
        UIPasteboard.general.string = code.user_code
        copied = true
    }

    private func run() async {
        code = nil
        error = nil
        left = 1
        copied = false
        let dc: DeviceCode
        do {
            dc = try await Core.loginStart()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            return
        }
        code = dc
        let started = Date()
        var interval = Double(max(dc.interval, 1))
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(interval))
            if Task.isCancelled { return }
            left = max(0, 1 - Date().timeIntervalSince(started) / Double(max(dc.expires_in, 1)))
            if left <= 0 { error = "The code expired."; return }
            guard let r = try? await Core.loginPoll(dc.device_code) else { continue } // a dropped connection is retried
            switch r.status {
            case "pending": continue
            case "slow_down": interval += 5
            case "denied": error = "Sign-in was cancelled."; return
            case "expired": error = "The code expired."; return
            case "approved":
                await account.signedIn(r)
                onApproved()
                return
            default: error = "Sign-in failed."; return
            }
        }
    }
}

/// The account sheet opened from the You tab's header and from sign-in prompts.
struct AccountSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Account").font(.titleLarge).foregroundStyle(Theme.text)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                }
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, 8)
            AccountScreen()
        }
        .background(Theme.bg)
        .presentationDragIndicator(.visible)
    }
}

/// Settings (from the top bar). The prototype has the account in it so far.
struct SettingsSheet: View {
    @EnvironmentObject private var account: Account
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HistoryReporter.settingKey) private var saveHistory = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Account").font(.labelLarge).foregroundStyle(Theme.link).padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 4)
                    NavigationLink {
                        AccountScreen().navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing: 16) {
                            if let info = account.info {
                                Avatar(url: info.avatar ?? "", size: 40)
                            } else {
                                Image(systemName: "person.crop.circle").font(.system(size: 24)).foregroundStyle(Theme.text2).frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.info?.name ?? "Sign in").font(.system(size: 16)).foregroundStyle(Theme.text)
                                Text(account.signedIn ? (account.info?.handle ?? "Signed in") : "Your home feed, subscriptions and playlists")
                                    .font(.bodySmall).foregroundStyle(Theme.text2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 14)).foregroundStyle(Theme.text2)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("settingsAccount")
                    Text("History & privacy").font(.labelLarge).foregroundStyle(Theme.link).padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 4)
                    Toggle(isOn: $saveHistory) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Save watch history").font(.system(size: 16)).foregroundStyle(Theme.text)
                            Text("Signed in, what you watch goes to your YouTube history")
                                .font(.bodySmall).foregroundStyle(Theme.text2)
                        }
                    }
                    .tint(Theme.accent)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    Text("Other settings aren't in the prototype yet.")
                        .font(.bodySmall).foregroundStyle(Theme.text2).padding(20)
                }
            }
            .background(Theme.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.text) }
                }
            }
        }
    }
}

/// What a tab shows signed out: why to sign in, and the button that does it.
struct SignInPrompt: View {
    let icon: String
    let title: String
    let text: String
    @State private var signingIn = false

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(Theme.text2)
                .frame(width: 88, height: 88)
                .background(Theme.chip, in: Circle())
            Text(title).font(.titleLarge).foregroundStyle(Theme.text).padding(.top, 20)
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center).padding(.top, 8)
            Button { signingIn = true } label: {
                Text("Sign in")
                    .font(.labelLarge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .frame(minHeight: 44)
                    .background(Theme.accent, in: Capsule())
            }
            .padding(.top, 24)
            .accessibilityIdentifier("signInPromptButton")
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $signingIn) { AccountSheet() }
    }
}
