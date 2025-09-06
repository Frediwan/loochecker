import SwiftUI

struct LocationDetailSheet: View {
    @State var location: LocationProfile
    @State private var newName: String
    @State private var isSaving = false
    @State private var showSuccess = false
    @State private var nameErrorMessage = ""
    let mainViewModel: MainViewModel

    let onUpdate: (LocationProfile) -> Void
    
    init(location: LocationProfile, mainViewModel: MainViewModel, onUpdate: @escaping (LocationProfile) -> Void) {
        self._location = State(initialValue: location)
        self._newName = State(initialValue: location.name)
        self.mainViewModel = mainViewModel
        self.onUpdate = onUpdate
    }
    
    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Standort bearbeiten")
                    .font(.title2).bold()
                // Standort-Code
                HStack {
                    Text("Code: \(location.invitationCode)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        UIPasteboard.general.string = location.invitationCode
                    }) {
                        Image(systemName: "doc.on.doc")
                        Text("Kopieren")
                    }
                }
                // Umbenennen
                VStack(alignment: .leading, spacing: 8) {
                    Text("Standortname ändern")
                        .font(.headline)
                    TextField("Neuer Name", text: $newName)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .autocapitalization(.words)
                        .disableAutocorrection(true)
                        .onChange(of: newName) {
                            validateNameInput()
                        }
                    
                    if !newName.isEmpty && !isValidNameInput {
                        Text(nameErrorMessage)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                    
                    Button(action: {
                        saveLocationName()
                    }) {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Speichern")
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(canSaveName ? Color.blue : Color.gray)
                                .cornerRadius(12)
                        }
                    }
                    .disabled(!canSaveName || isSaving)
                    if showSuccess {
                        Text("Name erfolgreich geändert!")
                            .foregroundColor(.green)
                    }
                }
                // Toiletten hinzufügen (Platzhalter)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Toiletten verwalten")
                        .font(.headline)
                    NavigationLink(destination: ToiletsView(location: location, mainViewModel: mainViewModel)) {
                        Text("Zu den Toiletten dieses Standorts")
                            .foregroundColor(.blue)
                    }
                }
                Spacer()
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            
        }
    }
    
    // MARK: - Computed Properties
    
    private var isValidNameInput: Bool {
        let trimmedName = newName.trimmingCharacters(in: .whitespaces)
        
        if trimmedName.isEmpty {
            nameErrorMessage = "Der Standortname darf nicht leer sein."
            return false
        }
        
        if trimmedName.count < 2 {
            nameErrorMessage = "Der Standortname muss mindestens 2 Zeichen lang sein."
            return false
        }
        
        if trimmedName.count > 50 {
            nameErrorMessage = "Der Standortname darf maximal 50 Zeichen lang sein."
            return false
        }
        
        if trimmedName == location.name {
            nameErrorMessage = "Der Name wurde nicht geändert."
            return false
        }
        
        return true
    }
    
    private var canSaveName: Bool {
        return isValidNameInput && !newName.trimmingCharacters(in: .whitespaces).isEmpty
    }
    
    // MARK: - Helper Methods
    
    private func validateNameInput() {
        _ = isValidNameInput
    }
    
    private func saveLocationName() {
        let trimmedName = newName.trimmingCharacters(in: .whitespaces)
        
        guard isValidNameInput else {
            return
        }
        
        isSaving = true
        var updated = location
        updated.name = trimmedName
        
        CloudKitManager.shared.saveLocation(updated) { success in
            DispatchQueue.main.async {
                isSaving = false
                if success {
                    location = updated
                    showSuccess = true
                    onUpdate(updated)
                    
                    // Erfolgsmeldung nach 2 Sekunden ausblenden
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        showSuccess = false
                    }
                }
            }
        }
    }
} 