import SwiftUI

struct NotchSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage {
            Section {
                PaneHeader(tab: .notch, text: "Your agents and switches beside the camera, and the rest of Perch when it opens.") {
                    Toggle("Show Perch in the notch", isOn: $prefs.notchEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                NotchPreview(
                    fullWing: prefs.notchShowsFullAgentText && prefs.agentParts.showsText ? prefs.notchWing : nil,
                    display: prefs.agentDisplay, parts: prefs.agentParts, showsOwls: prefs.showsOwls
                )
                    .opacity(prefs.notchEnabled ? 1 : 0.4)
            }

            Group {
                Section {
                    NotchScreenPicker()
                    Toggle(isOn: $prefs.notchHidesInFullScreen) {
                        Text("Hide it over full-screen apps")
                        Text("On a display without a notch. An agent's request still opens it.")
                    }
                } header: {
                    Text("Show It On")
                } footer: {
                    Footnote("On a display without a notch, Perch draws one while there's something to show. Point at the middle of the top edge to open it.")
                }

                Section("Show Agents") {
                    ChoiceRow(choices: AgentDisplay.allCases, selection: $prefs.agentDisplay, title: \.title) {
                        AgentDisplayThumbnail(display: $0)
                    }
                    Picker(selection: $prefs.agentEventSeconds) {
                        ForEach([4, 8, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                    } label: {
                        Text("Keep something new up for")
                        Text("When a session starts, asks or finishes.")
                    }
                    .disabled(prefs.agentDisplay == .never)
                }

                Section("Beside the Camera") {
                    ChoiceRow(choices: AgentParts.allCases, selection: $prefs.agentParts, title: \.title) {
                        AgentPartsThumbnail(parts: $0, showsOwls: prefs.showsOwls)
                    }
                    .disabled(prefs.agentDisplay == .never)
                    Toggle(isOn: $prefs.notchShowsFullAgentText) {
                        Text("Show full questions and plans")
                        Text("Makes the notch wider. Text that still doesn't fit scrolls.")
                    }
                    .disabled(prefs.agentDisplay == .never || !prefs.agentParts.showsText)
                    if prefs.notchShowsFullAgentText, prefs.agentParts.showsText {
                        LabeledContent("Width") {
                            HStack(spacing: 10) {
                                Slider(value: $prefs.notchWing, in: NotchWidth.range) { EmptyView() }
                                    .frame(width: 200)
                                Button("Reset") { prefs.notchWing = NotchWidth.standard }
                                    .disabled(prefs.notchWing == NotchWidth.standard)
                            }
                        }
                        .disabled(prefs.agentDisplay == .never)
                    }
                }

                Section {
                    NotchLightPicker()
                    Toggle("Glow around sessions in the open notch too", isOn: $prefs.sessionGlow)
                } header: {
                    Text("Light Under the Notch")
                } footer: {
                    Footnote("One for each agent: blue while it works, orange when it needs you, green when it's done.")
                }

                Section("Character") {
                    ChoiceRow(choices: ["owls", "dots"] + app.characters.names, selection: $prefs.character, title: characterTitle) {
                        CharacterThumbnail(name: $0)
                    }
                    LabeledContent {
                        CopyPromptButton(prompt: ClaudeSkill.characterPrompt)
                    } label: {
                        Text("Make your own")
                        Text("Give this prompt to Claude and say who it should be. It shows up here.")
                    }
                }

                Section("Behavior") {
                    Toggle("Open when the pointer rests on it", isOn: $prefs.notchExpandsOnHover)
                    Toggle(isOn: $prefs.notchShowsReadings) {
                        Text("Show storage, memory and network in it")
                        Text("Otherwise only when the disk or memory is nearly full. The menu always has them.")
                    }
                    Toggle("Show an icon while a switch is on", isOn: $prefs.notchShowsBadge)
                    Toggle("Show a message when something changes", isOn: $prefs.notchShowsHUD)
                    Toggle("Show a message when an agent finishes", isOn: $prefs.agentShowsFinished)
                        .disabled(!prefs.notchShowsHUD)
                }
            }
            .disabled(!prefs.notchEnabled)
        }
    }

    private func characterTitle(_ name: String) -> String {
        switch name {
        case "owls": "Owls"
        case "dots": "Dots"
        default: app.characters.packs[name]?.name ?? name
        }
    }
}

/// Copies a prompt, and says so for a moment.
struct CopyPromptButton: View {
    let prompt: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy Prompt") {
            ClaudeSkill.copy(prompt)
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
