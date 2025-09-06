import SwiftUI
import CloudKit
import Combine

@MainActor
class LocationsSettingsViewModel: ObservableObject {
    @Published var allLocations: [LocationProfile] = []
    @Published var newLocationName = ""
    @Published var isSavingLocation = false
    @Published var showLocationSuccess = false
    @Published var isLoading = true
    @Published var showError = false
    @Published var errorMessage = ""
    @Published var showDeleteAlert = false
    @Published var locationToDelete: LocationProfile? = nil
    @Published var showJoinLocationSheet = false
    @Published var editingLocation: LocationProfile? = nil
    @Published var editingLocationName = ""
    @Published var selectedLocation: LocationProfile? = nil
    @Published var navigateToToiletsView: LocationProfile? = nil
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    private var cancellables = Set<AnyCancellable>()
    
    init() {
        // Lade nur einmal beim Initialisieren
        loadLocations()
    }
    
    func loadLocations() {
        isLoading = true
        
        CloudKitManager.shared.fetchLocations { [weak self] locations in
            DispatchQueue.main.async {
                let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
                let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                let myLocations = locations.filter { 
                    $0.owner?.name == nickname || $0.owner?.userRecordID == userRecordID 
                }
                
                // Lade beigetretene Locations (bewährte invitationCodes Methode)
                let joinedCodes = self?.userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                
                if !joinedCodes.isEmpty {
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { [weak self] joinedLocations in
                        DispatchQueue.main.async {
                            // Lade zusätzlich geteilte Locations über UserProfile.joinedLocationRefs
                            CloudKitManager.shared.fetchJoinedLocations { [weak self] sharedLocations in
                                DispatchQueue.main.async {
                                    let filteredJoined = joinedLocations.filter { joined in
                                        (joined.owner?.name != nickname && joined.owner?.userRecordID != userRecordID) && 
                                        !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                                    }
                                    
                                    let filteredShared = sharedLocations.filter { shared in
                                        !myLocations.contains(where: { myLoc in myLoc.id == shared.id }) &&
                                        !filteredJoined.contains(where: { joined in joined.id == shared.id })
                                    }
                                    
                                    self?.allLocations = myLocations + filteredJoined + filteredShared
                                    self?.isLoading = false
                                    print("[DEBUG] LocationsSettingsViewModel: Geladene Locations - Eigene: \(myLocations.count), Beigetretene: \(filteredJoined.count), Geteilte: \(filteredShared.count)")
                                }
                            }
                        }
                    }
                } else {
                    // Nur geteilte Locations laden (falls keine invitationCodes vorhanden)
                    CloudKitManager.shared.fetchJoinedLocations { [weak self] sharedLocations in
                        DispatchQueue.main.async {
                            let filteredShared = sharedLocations.filter { shared in
                                !myLocations.contains(where: { myLoc in myLoc.id == shared.id })
                            }
                            
                            self?.allLocations = myLocations + filteredShared
                            self?.isLoading = false
                            print("[DEBUG] LocationsSettingsViewModel: Geladene Locations - Eigene: \(myLocations.count), Geteilte: \(filteredShared.count)")
                        }
                    }
                }
            }
        }
    }
    
    func createNewLocation() {
        guard canCreateLocation else { return }
        
        isSavingLocation = true
        let invitationCode = randomInvitationCode()
        let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
        
        let ownerMember = MemberProfile(
            id: userRecordID,
            name: nickname,
            userRecordID: userRecordID
        )
        
        let location = LocationProfile(
            id: UUID().uuidString,
            name: newLocationName,
            adress: "",
            icon: nil,
            isOwn: true,
            isShared: false, // Neue Locations sind standardmäßig nicht geteilt
            owner: ownerMember,
            members: [ownerMember],
            toilets: [],
            recordID: nil,
            invitationCode: invitationCode
        )
        
        CloudKitManager.shared.saveLocation(location) { [weak self] success in
            DispatchQueue.main.async {
                self?.isSavingLocation = false
                if success {
                    self?.showLocationSuccess = true
                    self?.newLocationName = ""
                    self?.allLocations.append(location)
                    
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        self?.showLocationSuccess = false
                        self?.loadLocations()
                    }
                } else {
                    self?.errorMessage = "Fehler beim Erstellen des Standorts."
                    self?.showError = true
                }
            }
        }
    }
    
    func updateLocationName(location: LocationProfile, newName: String) {
        let trimmedName = newName.trimmingCharacters(in: .whitespaces)
        
        // Validierung
        guard !trimmedName.isEmpty else {
            errorMessage = "Der Standortname darf nicht leer sein."
            showError = true
            return
        }
        
        guard trimmedName.count >= 2 else {
            errorMessage = "Der Standortname muss mindestens 2 Zeichen lang sein."
            showError = true
            return
        }
        
        guard trimmedName.count <= 50 else {
            errorMessage = "Der Standortname darf maximal 50 Zeichen lang sein."
            showError = true
            return
        }
        
        // Prüfe ob der Name bereits existiert (case-insensitive)
        let existingLocation = allLocations.first { 
            $0.name.lowercased() == trimmedName.lowercased() && $0.id != location.id 
        }
        if existingLocation != nil {
            errorMessage = "Ein Standort mit diesem Namen existiert bereits."
            showError = true
            return
        }
        
        var updated = location
        updated.name = trimmedName
        
        CloudKitManager.shared.saveLocation(updated) { [weak self] success in
            DispatchQueue.main.async {
                if success {
                    if let index = self?.allLocations.firstIndex(where: { $0.id == location.id }) {
                        self?.allLocations[index] = updated
                    }
                    // Benachrichtige andere Views
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    self?.errorMessage = "Fehler beim Aktualisieren des Standortnamens."
                    self?.showError = true
                }
            }
        }
    }
    
    func deleteLocation(_ location: LocationProfile) {
        CloudKitManager.shared.deleteLocationAndToilets(location: location) { [weak self] success in
            DispatchQueue.main.async {
                if success {
                    self?.allLocations.removeAll { $0.id == location.id }
                } else {
                    self?.errorMessage = "Fehler beim Löschen des Standorts."
                    self?.showError = true
                }
                self?.locationToDelete = nil
            }
        }
    }
    
    func leaveLocation(_ location: LocationProfile) {
        CloudKitManager.shared.removeMemberFromLocation(location: location) { [weak self] success in
            DispatchQueue.main.async {
                if success {
                    if var codes = self?.userDefaults?.stringArray(forKey: "joinedInvitationCodes") {
                        codes.removeAll { $0 == location.invitationCode }
                        self?.userDefaults?.set(codes, forKey: "joinedInvitationCodes")
                        self?.userDefaults?.synchronize()
                    }
                    self?.allLocations.removeAll { $0.id == location.id }
                } else {
                    self?.errorMessage = "Fehler beim Verlassen des Standorts"
                    self?.showError = true
                }
            }
        }
    }
    
    private func randomInvitationCode(length: Int = 6) -> String {
        let chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        return String((0..<length).map { _ in chars.randomElement()! })
    }
    
    var canCreateLocation: Bool {
        !newLocationName.isEmpty && 
        !allLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased())
    }
    
    func refreshData() {
        loadLocations()
    }
}
