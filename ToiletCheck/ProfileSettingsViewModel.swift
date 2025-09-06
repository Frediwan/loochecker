
import SwiftUI
import CloudKit
import Combine

@MainActor
class ProfileSettingsViewModel: ObservableObject {
    @Published var nickname: String = ""
    @Published var profileImage: UIImage?
    @Published var isSavingImage = false
    @Published var isLoading = true
    @Published var showError = false
    @Published var errorMessage = ""
    @Published var allLocations: [LocationProfile] = []
    @Published var isEditingNickname = false
    @Published var editingNickname = ""
    @Published var profileDeleted = false
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    private var cancellables = Set<AnyCancellable>()
    
    init() {
        print("[DEBUG] ProfileSettingsViewModel: INIT aufgerufen - profileDeleted: \(profileDeleted)")
        // Lade nur einmal beim Initialisieren
        loadProfile()
    }
    
    func loadProfile() {
        print("[DEBUG] ProfileSettingsViewModel: loadProfile() aufgerufen - profileDeleted: \(profileDeleted)")
        
        // Wenn das Profil gelöscht wurde, lade keine Daten
        guard !profileDeleted else {
            print("[DEBUG] ProfileSettingsViewModel: ❌ GUARD: Profil wurde gelöscht - lade keine Daten")
            isLoading = false
            nickname = ""
            profileImage = nil
            return
        }
        
        print("[DEBUG] ProfileSettingsViewModel: ✅ GUARD passed - lade Profil-Daten")
        
        // Lade Nickname zuerst aus UserDefaults (schnell)
        let savedNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        print("[DEBUG] ProfileSettingsViewModel: savedNickname aus UserDefaults: '\(savedNickname)'")
        
        if !savedNickname.isEmpty {
            self.nickname = savedNickname
            print("[DEBUG] ProfileSettingsViewModel: ✅ Nickname aus UserDefaults geladen: \(savedNickname)")
            // Kein Loading, da Daten bereits verfügbar sind
            isLoading = false
            print("[DEBUG] ProfileSettingsViewModel: isLoading = false (Nickname vorhanden)")
        } else {
            // Nur wenn kein Nickname vorhanden ist, setze isLoading auf true
            isLoading = true
            print("[DEBUG] ProfileSettingsViewModel: ⏳ isLoading = true (Kein Nickname in UserDefaults)")
        }
        
        // Lade Profilbild aus Cache, falls vorhanden
        if let cachedImage = AppData.shared.cachedProfileImage {
            self.profileImage = cachedImage
            print("[DEBUG] ProfileSettingsViewModel: Profilbild aus Cache geladen")
        }
        
        // Lade Profil aus CloudKit nur für Updates
        print("[DEBUG] ProfileSettingsViewModel: 🌐 Starte CloudKit fetchCurrentUserProfile")
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            DispatchQueue.main.async {
                print("[DEBUG] ProfileSettingsViewModel: 🌐 CloudKit fetchCurrentUserProfile Callback - profile: \(profile != nil ? "vorhanden" : "nil")")
                
                if let profile = profile {
                    print("[DEBUG] ProfileSettingsViewModel: ✅ CloudKit Profil gefunden: \(profile.name)")
                    // Aktualisiere Nickname nur wenn er sich geändert hat
                    if self?.nickname != profile.name {
                        self?.nickname = profile.name
                        UserDefaults.standard.set(profile.name, forKey: "nickname")
                        print("[DEBUG] ProfileSettingsViewModel: Nickname aus CloudKit aktualisiert: \(profile.name)")
                    } else {
                        print("[DEBUG] ProfileSettingsViewModel: Nickname unverändert: \(profile.name)")
                    }
                    
                    // Lade Profilbild nur wenn es noch nicht vorhanden ist
                    if let avatar = profile.avatar, self?.profileImage == nil {
                        print("[DEBUG] ProfileSettingsViewModel: Lade Profilbild für Avatar: \(avatar)")
                        self?.loadProfileImage(avatarReference: avatar)
                    } else {
                        print("[DEBUG] ProfileSettingsViewModel: Profilbild bereits vorhanden oder kein Avatar")
                    }
                } else {
                    print("[DEBUG] ProfileSettingsViewModel: ❌ Kein CloudKit-Profil gefunden")
                    // Fallback auf UserDefaults wenn kein CloudKit-Profil
                    if self?.nickname.isEmpty ?? true {
                        self?.nickname = savedNickname
                        print("[DEBUG] ProfileSettingsViewModel: Fallback zu UserDefaults Nickname: \(savedNickname)")
                    }
                }
                
                // Setze Loading auf false nach CloudKit-Aufruf
                self?.isLoading = false
                print("[DEBUG] ProfileSettingsViewModel: ✅ isLoading = false (CloudKit-Aufruf abgeschlossen)")
                
                // Lade auch Locations für die Profil-Löschung
                self?.loadLocations()
            }
        }
    }
    
    private func loadLocations() {
        CloudKitManager.shared.fetchLocations { [weak self] locations in
            DispatchQueue.main.async {
                let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
                let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                let myLocations = locations.filter { 
                    $0.owner?.name == nickname || $0.owner?.userRecordID == userRecordID 
                }
                
                // Lade beigetretene Locations
                let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
                let joinedCodes = userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                
                if !joinedCodes.isEmpty {
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { [weak self] joinedLocations in
                        DispatchQueue.main.async {
                            let filteredJoined = joinedLocations.filter { joined in
                                (joined.owner?.name != nickname && joined.owner?.userRecordID != userRecordID) && 
                                !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                            }
                            self?.allLocations = myLocations + filteredJoined
                            self?.isLoading = false
                        }
                    }
                } else {
                    self?.allLocations = myLocations
                    self?.isLoading = false
                }
            }
        }
    }
    
    func startNicknameEdit() {
        editingNickname = nickname
        isEditingNickname = true
    }
    
    func cancelNicknameEdit() {
        isEditingNickname = false
        editingNickname = ""
    }
    
    func saveNickname() {
        guard !editingNickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Nickname darf nicht leer sein."
            showError = true
            return
        }
        
        let newNickname = editingNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldNickname = nickname
        
        // Sofortige UI-Aktualisierung
        nickname = newNickname
        UserDefaults.standard.set(newNickname, forKey: "nickname")
        isEditingNickname = false
        editingNickname = ""
        
        print("[DEBUG] ProfileSettingsViewModel: Nickname sofort in UI aktualisiert: \(newNickname)")
        
        // CloudKit-Speicherung im Hintergrund
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            if let profile = profile {
                var updatedProfile = profile
                updatedProfile.name = newNickname
                
                CloudKitManager.shared.saveMemberProfile(updatedProfile) { [weak self] success in
                    DispatchQueue.main.async {
                        if success {
                            print("[DEBUG] ProfileSettingsViewModel: Nickname in CloudKit gespeichert: \(newNickname)")
                            
                            // Benachrichtige andere Views
                            NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                            
                            // Aktualisiere alle Standorte des Benutzers mit dem neuen Nickname
                            self?.updateUserLocationsWithNewNickname(newNickname)
                        } else {
                            // Bei Fehler: UI zurücksetzen
                            self?.nickname = oldNickname
                            UserDefaults.standard.set(oldNickname, forKey: "nickname")
                            self?.errorMessage = "Fehler beim Speichern des Nicknames."
                            self?.showError = true
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    // Bei Fehler: UI zurücksetzen
                    self?.nickname = oldNickname
                    UserDefaults.standard.set(oldNickname, forKey: "nickname")
                    self?.errorMessage = "Profil nicht gefunden."
                    self?.showError = true
                }
            }
        }
    }
    
    func saveNicknameFromSheet() {
        let newNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        
        guard !newNickname.isEmpty else {
            errorMessage = "Nickname darf nicht leer sein."
            showError = true
            return
        }
        
        // Sofortige UI-Aktualisierung
        UserDefaults.standard.set(newNickname, forKey: "nickname")
        
        print("[DEBUG] ProfileSettingsViewModel: Nickname sofort in UI aktualisiert: \(newNickname)")
        
        // CloudKit-Speicherung im Hintergrund
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            if let profile = profile {
                var updatedProfile = profile
                updatedProfile.name = newNickname
                
                CloudKitManager.shared.saveMemberProfile(updatedProfile) { [weak self] success in
                    DispatchQueue.main.async {
                        if success {
                            print("[DEBUG] ProfileSettingsViewModel: Nickname in CloudKit gespeichert: \(newNickname)")
                            
                            // Benachrichtige andere Views
                            NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                            
                            // Aktualisiere alle Standorte des Benutzers mit dem neuen Nickname
                            self?.updateUserLocationsWithNewNickname(newNickname)
                        } else {
                            // Bei Fehler: UI zurücksetzen
                            self?.nickname = oldNickname
                            UserDefaults.standard.set(oldNickname, forKey: "nickname")
                            self?.errorMessage = "Fehler beim Speichern des Nicknames."
                            self?.showError = true
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    // Bei Fehler: UI zurücksetzen
                    self?.nickname = oldNickname
                    UserDefaults.standard.set(oldNickname, forKey: "nickname")
                    self?.errorMessage = "Profil nicht gefunden."
                    self?.showError = true
                }
            }
        }
    }
    
    private func updateUserLocationsWithNewNickname(_ newNickname: String) {
        let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
        
        // Finde alle Standorte, die dem Benutzer gehören
        let userLocations = allLocations.filter { location in
            location.owner?.userRecordID == userRecordID
        }
        
        print("[DEBUG] Aktualisiere \(userLocations.count) Standorte mit neuem Nickname: \(newNickname)")
        
        for location in userLocations {
            var updatedLocation = location
            if let owner = updatedLocation.owner {
                updatedLocation.owner = MemberProfile(
                    id: owner.id,
                    name: newNickname,
                    userRecordID: owner.userRecordID,
                    avatar: owner.avatar,
                    recordID: owner.recordID,
                    joinedLocationRefs: owner.joinedLocationRefs
                )
            }
            
            // Aktualisiere auch die Mitgliederliste
            updatedLocation.members = updatedLocation.members.map { member in
                if member.userRecordID == userRecordID {
                    return MemberProfile(
                        id: member.id,
                        name: newNickname,
                        userRecordID: member.userRecordID,
                        avatar: member.avatar,
                        recordID: member.recordID,
                        joinedLocationRefs: member.joinedLocationRefs
                    )
                }
                return member
            }
            
            // Speichere die aktualisierte Location
            CloudKitManager.shared.saveLocation(updatedLocation) { success in
                if success {
                    print("[DEBUG] Location '\(location.name)' erfolgreich mit neuem Nickname aktualisiert")
                } else {
                    print("[ERROR] Fehler beim Aktualisieren der Location '\(location.name)'")
                }
            }
        }
    }
    
    func deleteProfile() {
        print("[DEBUG] 🗑️ ProfileSettingsViewModel: deleteProfile() aufgerufen")
        print("[DEBUG] 🗑️ ProfileSettingsViewModel: Vor Löschung - profileDeleted: \(profileDeleted), nickname: '\(nickname)'")
        isLoading = true
        print("[DEBUG] 🗑️ ProfileSettingsViewModel: isLoading = true gesetzt")
        
        // Verwende die neue vollständige Löschfunktion aus CloudKitManager
        CloudKitManager.shared.deleteCompleteUserProfile { [weak self] success, errorMsg in
            DispatchQueue.main.async {
                if success {
                    print("[DEBUG] 🗑️✅ ProfileSettingsViewModel: Vollständige Profil-Löschung erfolgreich!")
                    
                    // Setze den profileDeleted State, um weitere Datenladungen zu verhindern
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Setze profileDeleted = true")
                    self?.profileDeleted = true
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Lösche nickname und profileImage")
                    self?.nickname = ""
                    self?.profileImage = nil
                    
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Nach Löschung - profileDeleted: \(self?.profileDeleted ?? false), nickname: '\(self?.nickname ?? "")'")
                    
                    // Benachrichtige andere Views über die vollständige Löschung
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Sende .reloadLocationsAndToilets Notification")
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    
                    // Benachrichtige Map Pins über Profil-Löschung (verhindert Abstürze)
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Sende .profileDeleted Notification")
                    NotificationCenter.default.post(name: .profileDeleted, object: nil)
                    
                    // WICHTIG: Setze @AppStorage Nickname in allen Views zurück
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Sende .resetAppStorageNickname Notification")
                    NotificationCenter.default.post(name: .resetAppStorageNickname, object: nil)
                    
                    // Navigiere zur StartView für neuen Nickname
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Sende .navigateToStartView Notification")
                    NotificationCenter.default.post(name: .navigateToStartView, object: nil)
                    
                    print("[DEBUG] 🗑️ ProfileSettingsViewModel: Setze isLoading = false")
                    self?.isLoading = false
                } else {
                    print("[ERROR] ❌ Fehler bei der vollständigen Profil-Löschung: \(errorMsg ?? "Unbekannter Fehler")")
                    self?.errorMessage = errorMsg ?? "Fehler beim Löschen des Profils"
                    self?.showError = true
                    self?.isLoading = false
                }
            }
        }
    }
    
    func refreshData() {
        loadProfile()
    }
    
    func reloadProfileImage() {
        print("[DEBUG] 🖼️ ProfileSettingsViewModel: reloadProfileImage() aufgerufen - profileDeleted: \(profileDeleted)")
        
        // Wenn das Profil gelöscht wurde, lade kein Profilbild
        guard !profileDeleted else {
            print("[DEBUG] 🖼️❌ ProfileSettingsViewModel: GUARD: Profil wurde gelöscht - lade kein Profilbild")
            profileImage = nil
            return
        }
        
        print("[DEBUG] 🖼️✅ ProfileSettingsViewModel: GUARD passed - lade Profilbild")
        
        // Prüfe zuerst den Cache
        if let cachedImage = AppData.shared.cachedProfileImage {
            profileImage = cachedImage
            print("[DEBUG] ProfileSettingsViewModel: Profilbild aus Cache geladen")
            return
        }
        
        // Prüfe dann, ob bereits ein Profilbild geladen ist
        if profileImage != nil {
            print("[DEBUG] Profilbild bereits geladen - überspringe Neuladen")
            return
        }
        
        // Lade das Profilbild nur wenn es noch nicht vorhanden ist
        print("[DEBUG] Lade Profilbild aus CloudKit")
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            DispatchQueue.main.async {
                if let profile = profile, let avatar = profile.avatar {
                    self?.loadProfileImage(avatarReference: avatar)
                } else {
                    self?.profileImage = nil
                }
            }
        }
    }
    
    func forceReloadProfileImage() {
        // Erzwinge das Neuladen des Profilbilds (z.B. nach Änderungen)
        print("[DEBUG] Erzwinge Neuladen des Profilbilds")
        profileImage = nil // Lösche das aktuelle Bild
        reloadProfileImage() // Lade es neu
    }
    
    // MARK: - Profilbild Funktionen
    
    func saveProfileImage(_ image: UIImage) {
        isSavingImage = true
        
        // Setze das Bild sofort für optimistische UI-Updates
        self.profileImage = image
        
        // Speichere sofort in UserDefaults für schnellen Zugriff
        if let imageData = image.jpegData(compressionQuality: 0.8) {
            CloudKitManager.shared.saveProfileImageData(imageData)
        }
        
        // Konvertiere UIImage zu Data
        guard let imageData = image.jpegData(compressionQuality: 0.8) else {
            errorMessage = "Fehler beim Konvertieren des Bildes."
            showError = true
            isSavingImage = false
            return
        }
        
        // Erstelle einen eindeutigen Dateinamen
        let fileName = "profile_\(UUID().uuidString).jpg"
        
        // Speichere das Bild in CloudKit
        CloudKitManager.shared.saveImageToCloudKit(imageData: imageData, fileName: fileName) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let assetURL):
                    // Speichere die Referenz im Profil
                    self?.updateProfileWithImageReference(assetURL)
                case .failure(let error):
                    self?.errorMessage = "Fehler beim Speichern des Profilbilds: \(error.localizedDescription)"
                    self?.showError = true
                    self?.isSavingImage = false
                    // Rollback bei Fehler
                    self?.profileImage = nil
                }
            }
        }
    }
    
    private func updateProfileWithImageReference(_ imageReference: String) {
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            if let profile = profile {
                var updatedProfile = profile
                updatedProfile.avatar = imageReference
                
                CloudKitManager.shared.saveMemberProfile(updatedProfile) { [weak self] success in
                    DispatchQueue.main.async {
                        if success {
                            // Aktualisiere den Cache und UserDefaults mit dem neuen Bild
                            if let newImage = self?.profileImage {
                                AppData.shared.cachedProfileImage = newImage
                                // Speichere auch in UserDefaults für schnellen Zugriff
                                if let imageData = newImage.jpegData(compressionQuality: 0.8) {
                                    CloudKitManager.shared.saveProfileImageData(imageData)
                                }
                            }
                            print("[DEBUG] Profilbild erfolgreich in CloudKit gespeichert und Cache/UserDefaults aktualisiert")
                            
                            // Benachrichtige andere Views über das neue Profilbild
                            NotificationCenter.default.post(name: .profileImageUpdated, object: nil)
                        } else {
                            self?.errorMessage = "Fehler beim Aktualisieren des Profils."
                            self?.showError = true
                            // Rollback bei Fehler
                            self?.profileImage = nil
                        }
                        self?.isSavingImage = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self?.errorMessage = "Profil nicht gefunden."
                    self?.showError = true
                    self?.isSavingImage = false
                    // Rollback bei Fehler
                    self?.profileImage = nil
                }
            }
        }
    }
    
    func deleteProfileImage() {
        isSavingImage = true
        
        // Lösche das Bild sofort aus der UI
        self.profileImage = nil
        
        // Lösche aus UserDefaults (beide Keys)
        CloudKitManager.shared.clearProfileImageCache()
        print("[DEBUG] Profilbild aus UserDefaults gelöscht")
        
        // Lösche aus CloudKit
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            if let profile = profile {
                var updatedProfile = profile
                updatedProfile.avatar = "" // Leere Referenz
                
                CloudKitManager.shared.saveMemberProfile(updatedProfile) { [weak self] success in
                    DispatchQueue.main.async {
                        if success {
                            // Lösche auch aus dem Cache
                            AppData.shared.cachedProfileImage = nil
                            print("[DEBUG] Profilbild erfolgreich aus CloudKit und Cache gelöscht")
                            
                            // Benachrichtige andere Views
                            NotificationCenter.default.post(name: .profileImageUpdated, object: nil)
                        } else {
                            self?.errorMessage = "Fehler beim Löschen des Profilbilds."
                            self?.showError = true
                        }
                        self?.isSavingImage = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self?.errorMessage = "Profil nicht gefunden."
                    self?.showError = true
                    self?.isSavingImage = false
                }
            }
        }
    }
    
    private func loadProfileImage(avatarReference: String) {
        guard !avatarReference.isEmpty else {
            print("[DEBUG] Leere Avatar-Referenz, setze Profilbild auf nil")
            self.profileImage = nil
            return
        }
        
        // Prüfe zuerst UserDefaults (schnellster Zugriff)
        if let imageData = CloudKitManager.shared.loadProfileImageData(),
           let image = UIImage(data: imageData) {
            self.profileImage = image
            print("[DEBUG] Profilbild aus UserDefaults geladen")
            return
        }
        
        CloudKitManager.shared.loadImageFromCloudKit(assetReference: avatarReference) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let image):
                    self?.profileImage = image
                    // Cache wird bereits in loadImageFromCloudKit gesetzt
                    // Speichere auch in UserDefaults für zukünftige schnelle Zugriffe
                    if let imageData = image.jpegData(compressionQuality: 0.8) {
                        CloudKitManager.shared.saveProfileImageData(imageData)
                    }
                    print("[DEBUG] Profilbild erfolgreich geladen")
                case .failure(let error):
                    print("[ERROR] Fehler beim Laden des Profilbilds: \(error.localizedDescription)")
                    // Fallback: Verwende den ersten Buchstaben des Nicknames
                    self?.profileImage = nil
                }
            }
        }
    }
}
