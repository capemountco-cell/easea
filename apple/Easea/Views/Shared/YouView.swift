import SwiftUI
import UserNotifications
import EaseaCore

/// Settings: how aggressive the automatic cut is, and notifications.
struct YouView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProjectStore.self) private var store
    @Environment(CloudAccount.self) private var account
    @State private var notificationsAllowed: Bool?
    @State private var shareQuality = QualityReporter.isEnabled
    @State private var sharpenText = TextSharpening.isEnabled
    @State private var sharpenCustom = TextSharpening.includesCustom

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    let edited = store.projects.filter { $0.status == .ready && $0.edl != nil }
                    let removed = edited.reduce(0.0) { $0 + max(0, $1.footageDuration - ($1.edl?.duration ?? $1.footageDuration)) }
                    HStack(spacing: 12) {
                        GlassCard(glow: Theme.green, radius: 22) {
                            VStack(alignment: .leading, spacing: 10) {
                                StatusTitle(title: "Edited", status: "All time", color: Theme.green)
                                Text("\(edited.count)").font(.system(size: 44, weight: .ultraLight))
                            }
                        }
                        GlassCard(glow: Theme.amber, radius: 22) {
                            VStack(alignment: .leading, spacing: 10) {
                                StatusTitle(title: "Cut out", status: "All time", color: Theme.amber)
                                Text(removed.clockString).font(.system(size: 44, weight: .ultraLight)).minimumScaleFactor(0.5).lineLimit(1)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                Section {
                    Picker("Editing style", selection: $settings.pace) {
                        ForEach(EditPace.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Remove retakes", isOn: $settings.cutOptions.removeRetakes)
                    Toggle("Remove filler words (um, uh)", isOn: $settings.cutOptions.removeFillers)
                    LabeledContent("Longest pause kept") {
                        Slider(value: $settings.cutOptions.maxPause, in: 0.1...1.0) {
                            Text("Longest pause")
                        } minimumValueLabel: { Text("Tight") } maximumValueLabel: { Text("Relaxed") }
                    }
                    LabeledContent("Breathing room") {
                        Slider(value: $settings.cutOptions.padding, in: 0...0.3)
                    }
                    LabeledContent("Silence level") {
                        Slider(value: $settings.cutOptions.silenceThreshold, in: -55 ... -25) {
                            Text("Silence level")
                        } minimumValueLabel: { Text("Quiet room") } maximumValueLabel: { Text("Noisy") }
                    }
                    Toggle("Overlap audio by default", isOn: $settings.defaultOverlapAudio)
                    Button("Reset to defaults") {
                        settings.cutOptions = CutOptions()
                    }
                } header: {
                    Text("Automatic cut")
                } footer: {
                    Text("Tight cuts rambling and filler hard; Relaxed only removes mistakes. Use “Rebuild with current settings” in the editor to apply pause and silence changes to an existing cut.")
                }

                Section {
                    Toggle("Sharpen on-screen text", isOn: $sharpenText)
                        .frame(minHeight: 44)
                        .onChange(of: sharpenText) { _, on in TextSharpening.isEnabled = on }
                    Toggle("Include stylized text", isOn: $sharpenCustom)
                        .frame(minHeight: 44)
                        .disabled(!sharpenText)
                        .onChange(of: sharpenCustom) { _, on in TextSharpening.includesCustom = on }
                } header: {
                    Text("Export quality")
                } footer: {
                    Text("Titles, captions and labels already in your video are redrawn at full resolution, so they stay crisp when the video is cropped or zoomed. Decorative or animated lettering is left as filmed unless you include stylized text.")
                }

                Section("Notifications") {
                    if notificationsAllowed == true {
                        Label("You'll be notified when cuts are ready", systemImage: "bell.badge.fill")
                    } else {
                        Button("Notify me when cuts are ready") {
                            Task { notificationsAllowed = await Notifications.requestPermission() }
                        }
                    }
                }

                if account.isAvailable {
                    AccountSection()
                }

                Section {
                    Label(account.isSignedIn
                          ? "Your videos sync to your account so your other devices can open them. To make your edit, Vidmate sends the transcript of what you said to its servers."
                          : "Your videos stay on this device unless you sign in to sync. To make your edit, Vidmate sends the transcript of what you said to its servers.",
                          systemImage: "lock.shield")
                        .font(.footnote)
                    if account.isAvailable {
                        Toggle("Help improve editing", isOn: $shareQuality)
                            .frame(minHeight: 44)
                            .onChange(of: shareQuality) { _, on in QualityReporter.isEnabled = on }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    if account.isAvailable {
                        Text("Sends anonymous numbers about each edit, like its length, how much was cut and whether you changed it, so automatic editing gets better. Never your video, voice, words or account.")
                    }
                }

                Section("Storage") {
                    LabeledContent("Cuts", value: "\(store.projects.count)")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 90) }
            .navigationTitle("You")
            .task {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                notificationsAllowed = status == .authorized || status == .provisional
            }
        }
    }
}
