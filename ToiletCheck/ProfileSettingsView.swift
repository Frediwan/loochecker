import SwiftUI
import UIKit
import PhotosUI
import CloudKit

struct ProfileSettingsView: View {
    @StateObject private var viewModel = ProfileSettingsViewModel()
    @State private var showImagePicker = false
    @State private var showDeleteProfileAlert = false
    @State private var showNicknameEditSheet = false
    @State private var isCheckingForUpdates = false
    @State private var updateAvailable = false
    @State private var showUpdateAlert = false
    @State private var showNoUpdateAlert = false
    @State private var showErrorAlert = false
    @State private var errorMessage = ""
    
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Profilbild-Sektion
                profileImageSection
                
                // Nickname-Sektion
                nicknameSection
                
                // Profil löschen Button
                deleteProfileSection
                
                Spacer(minLength: 40)
                
                // App Version am unteren Rand
                appVersionSection
            }
            .padding(.top)
        }
        .background(
            LinearGradient(
                gradient: Gradient(colors: [
                    Color("bg-color"),  // bg-color oben
                    Color.white        // Weiß unten
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .alert("Fehler", isPresented: $viewModel.showError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(viewModel.errorMessage)
        }
        .alert("Profil löschen?", isPresented: $showDeleteProfileAlert) {
            Button("Abbrechen", role: .cancel) { }
            Button("Löschen", role: .destructive) {
                viewModel.deleteProfile()
            }
        } message: {
            Text("ACHTUNG: Diese Aktion kann nicht rückgängig gemacht werden! Alle deine Standorte, Toiletten und Mitgliedschaften werden unwiderruflich gelöscht.")
        }
        .alert("Update verfügbar", isPresented: $showUpdateAlert) {
            Button("Später", role: .cancel) { }
            Button("Jetzt aktualisieren") {
                openAppStore()
            }
        } message: {
            Text("Eine neue Version von ToiletCheck ist verfügbar. Möchtest du jetzt aktualisieren?")
        }
        .alert("Keine Updates verfügbar", isPresented: $showNoUpdateAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Deine Version von ToiletCheck ist aktuell.")
        }
        .alert("Fehler", isPresented: $showErrorAlert) {
            Button("OK", role: .cancel) { }
            Button("App Store öffnen") {
                openAppStore()
            }
        } message: {
            Text(errorMessage)
        }
        .onAppear {
            print("[DEBUG] 📱 ProfileSettingsView: onAppear aufgerufen")
            print("[DEBUG] 📱 ProfileSettingsView: viewModel.profileDeleted: \(viewModel.profileDeleted)")
            print("[DEBUG] 📱 ProfileSettingsView: viewModel.isLoading: \(viewModel.isLoading)")
            print("[DEBUG] 📱 ProfileSettingsView: viewModel.nickname: '\(viewModel.nickname)'")
            // Lade das Profilbild neu beim Erscheinen der View
            viewModel.reloadProfileImage()
        }
        .sheet(isPresented: $showImagePicker) {
            ImagePicker(
                image: $viewModel.profileImage,
                onImageSelected: { selectedImage in
                    viewModel.saveProfileImage(selectedImage)
                }
            )
        }
        .sheet(isPresented: $showNicknameEditSheet) {
            NicknameEditView(
                nickname: $viewModel.nickname,
                onSave: {
                    viewModel.saveNicknameFromSheet()
                    showNicknameEditSheet = false
                },
                onCancel: {
                    showNicknameEditSheet = false
                }
            )
        }
        .navigationTitle("Profil")
        .navigationBarTitleDisplayMode(.inline)
    }
    
    // MARK: - View Components
    
    private var profileImageSection: some View {
        VStack(spacing: 16) {
            // Profilbild mit Kamera-Icon direkt darauf
            ZStack {
                if let profileImage = viewModel.profileImage {
                    Image(uiImage: profileImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 120, height: 120)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.blue, lineWidth: 3))
                } else {
                    // Fallback: Erster Buchstabe des Nicknames
                    Circle()
                        .fill(Color.blue.opacity(0.1))
                        .frame(width: 120, height: 120)
                        .overlay(Circle().stroke(Color.blue, lineWidth: 3))
                    
                    Text(viewModel.nickname.isEmpty ? "?" : String(viewModel.nickname.prefix(1)).uppercased())
                        .font(.system(size: 48, weight: .bold))
                        .foregroundColor(.blue)
                }
                
                // Kamera-Icon und Trash-Icon direkt auf dem Profilbild
                VStack {
                    Spacer()
                    HStack {
                        // Trash-Icon (nur anzeigen wenn Profilbild vorhanden ist)
                        if viewModel.profileImage != nil {
                            Button(action: {
                                viewModel.deleteProfileImage()
                            }) {
                                if viewModel.isSavingImage {
                                    ProgressView()
                                        .scaleEffect(0.8)
                                        .frame(width: 28, height: 28)
                                        .background(Color.red)
                                        .clipShape(Circle())
                                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                        .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 1)
                                } else {
                                    Image(systemName: "trash.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(width: 28, height: 28)
                                        .background(Color.red)
                                        .clipShape(Circle())
                                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                        .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 1)
                                }
                            }
                            .disabled(viewModel.isSavingImage)
                        }
                        
                        Spacer()
                        
                        // Kamera-Icon
                        Button(action: {
                            showImagePicker = true
                        }) {
                            if viewModel.isSavingImage {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .frame(width: 28, height: 28)
                                    .background(Color.blue)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 1)
                            } else {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(width: 28, height: 28)
                                    .background(Color.blue)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 1)
                            }
                        }
                        .disabled(viewModel.isSavingImage)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
            
            Text("Profilbild ändern")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private var nicknameSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nickname")
                .font(.headline)
                .foregroundColor(.primary)
            
            if viewModel.isLoading {
                ProgressView("Lade Profil...")
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                HStack {
                    Text(viewModel.nickname.isEmpty ? "Kein Nickname gesetzt" : viewModel.nickname)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundColor(viewModel.nickname.isEmpty ? .secondary : .primary)
                    
                    Spacer()
                    
                    Button(action: {
                        showNicknameEditSheet = true
                    }) {
                        Image(systemName: "pencil.circle")
                            .font(.title2)
                            .foregroundColor(.blue)
                    }
                }
                .padding()
                .background(Color(.systemGray6))
                .cornerRadius(12)
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private var deleteProfileSection: some View {
        VStack(spacing: 12) {
            Button(action: {
                showDeleteProfileAlert = true
            }) {
                HStack {
                    Image(systemName: "trash.circle.fill")
                        .foregroundColor(.red)
                    Text("Gesamtes Profil löschen")
                        .fontWeight(.medium)
                        .foregroundColor(.red)
                    Spacer()
                }
                .padding()
                .background(Color.red.opacity(0.1))
                .cornerRadius(12)
            }
            .buttonStyle(PlainButtonStyle())
            
            Text("Diese Aktion kann nicht rückgängig gemacht werden")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private var appVersionSection: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                Text("App Version")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                Text(getAppVersion())
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Button(action: {
                checkForUpdates()
            }) {
                HStack(spacing: 8) {
                    if isCheckingForUpdates {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: updateAvailable ? "exclamationmark.triangle.fill" : "arrow.clockwise")
                            .font(.caption)
                    }
                    Text(isCheckingForUpdates ? "Prüfe..." : (updateAvailable ? "Update verfügbar" : "Auf Updates prüfen"))
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .foregroundColor(updateAvailable ? Color.orange : Color.blue)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background((updateAvailable ? Color.orange : Color.blue).opacity(0.1))
                .cornerRadius(8)
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isCheckingForUpdates)
        }
        .padding(.horizontal)
    }
    
    private func getAppVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
    
    private func checkForUpdates() {
        isCheckingForUpdates = true
        
        // Hole die aktuelle App-Version
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        
        // Erstelle URL für App Store API - verwende die App ID direkt
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=6747179368") else {
            isCheckingForUpdates = false
            return
        }
        
        URLSession.shared.dataTask(with: url) { data, response, error in
            DispatchQueue.main.async {
                self.isCheckingForUpdates = false
                
                if let error = error {
                    print("[DEBUG] Fehler beim Prüfen auf Updates: \(error.localizedDescription)")
                    self.errorMessage = "Netzwerkfehler: \(error.localizedDescription)"
                    self.showErrorAlert = true
                    return
                }
                
                guard let data = data else {
                    print("[DEBUG] Keine Daten beim Prüfen auf Updates erhalten")
                    self.errorMessage = "Keine Daten vom App Store erhalten"
                    self.showErrorAlert = true
                    return
                }
                
                do {
                    if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        print("[DEBUG] iTunes API Response: \(json)")
                        
                        if let results = json["results"] as? [[String: Any]] {
                            if results.isEmpty {
                                print("[DEBUG] Keine App im App Store gefunden")
                                self.errorMessage = "App nicht im App Store gefunden. Möglicherweise ist sie noch nicht veröffentlicht."
                                self.showErrorAlert = true
                                return
                            }
                            
                            if let firstResult = results.first,
                               let storeVersion = firstResult["version"] as? String {
                                
                                print("[DEBUG] App Store Version gefunden: \(storeVersion)")
                                
                                // Vergleiche Versionen
                                if self.compareVersions(currentVersion, storeVersion) < 0 {
                                    self.updateAvailable = true
                                    self.showUpdateAlert = true
                                    print("[DEBUG] Update verfügbar: App Store Version \(storeVersion), aktuelle Version \(currentVersion)")
                                } else {
                                    self.showNoUpdateAlert = true
                                    print("[DEBUG] Keine Updates verfügbar: App Store Version \(storeVersion), aktuelle Version \(currentVersion)")
                                }
                            } else {
                                print("[DEBUG] Keine Version in App Store Daten gefunden")
                                self.errorMessage = "Keine Versionsinformationen im App Store gefunden"
                                self.showErrorAlert = true
                            }
                        } else {
                            print("[DEBUG] Keine Ergebnisse in iTunes API Response")
                            self.errorMessage = "Unerwartete Antwort vom App Store"
                            self.showErrorAlert = true
                        }
                    }
                } catch {
                    print("[DEBUG] Fehler beim Parsen der Update-Daten: \(error.localizedDescription)")
                    self.errorMessage = "Fehler beim Verarbeiten der Update-Daten"
                    self.showErrorAlert = true
                }
            }
        }.resume()
    }
    
    private func compareVersions(_ version1: String, _ version2: String) -> Int {
        let components1 = version1.components(separatedBy: ".").compactMap { Int($0) }
        let components2 = version2.components(separatedBy: ".").compactMap { Int($0) }
        
        let maxLength = max(components1.count, components2.count)
        
        for i in 0..<maxLength {
            let v1 = i < components1.count ? components1[i] : 0
            let v2 = i < components2.count ? components2[i] : 0
            
            if v1 < v2 { return -1 }
            if v1 > v2 { return 1 }
        }
        
        return 0
    }
    
    private func openAppStore() {
        // Öffne direkt die App-Seite im App Store
        if let appStoreURL = URL(string: "https://apps.apple.com/app/id6747179368") {
            UIApplication.shared.open(appStoreURL)
        }
    }

}

// MARK: - Image Picker
struct ImagePicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss
    var onImageSelected: (UIImage) -> Void
    
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: ImagePicker
        
        init(_ parent: ImagePicker) {
            self.parent = parent
        }
        
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            
            guard let provider = results.first?.itemProvider else { return }
            
            if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { image, _ in
                    DispatchQueue.main.async {
                        if let selectedImage = image as? UIImage {
                            self.parent.image = selectedImage
                            // Rufe den Callback auf
                            self.parent.onImageSelected(selectedImage)
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    ProfileSettingsView()
}
