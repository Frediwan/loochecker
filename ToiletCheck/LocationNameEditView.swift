import SwiftUI

struct LocationNameEditView: View {
    let location: LocationProfile
    let onSave: (String) -> Void
    let onCancel: () -> Void
    let existingNames: [String] // Für Duplikat-Prüfung
    
    @State private var tempLocationName: String = ""
    @State private var showError = false
    @State private var errorMessage = ""
    
    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("Standortname bearbeiten")
                    .font(.headline)
                    .padding(.top)
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Neuer Standortname:")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    
                    TextField("Standortname eingeben", text: $tempLocationName)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .autocapitalization(.words)
                        .disableAutocorrection(true)
                        .onChange(of: tempLocationName) {
                            // Validierung wird automatisch durch isValidInput computed property durchgeführt
                        }
                        .padding(.horizontal)
                    
                    if !tempLocationName.isEmpty && !isValidInput {
                        Text(getErrorMessage())
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(.horizontal)
                    }
                }
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Der Standortname wird für alle Mitglieder sichtbar sein.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.horizontal)
                }
                
                Spacer()
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(
                leading: Button("Abbrechen") {
                    onCancel()
                },
                trailing: Button("Speichern") {
                    saveLocationName()
                }
                .disabled(!isValidInput || tempLocationName.trimmingCharacters(in: .whitespaces).isEmpty)
            )
            .alert("Fehler", isPresented: $showError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                tempLocationName = location.name
            }
        }
    }
    
    private var isValidInput: Bool {
        let trimmedName = tempLocationName.trimmingCharacters(in: .whitespaces)
        
        if trimmedName.isEmpty {
            return false
        }
        
        if trimmedName.count < 2 {
            return false
        }
        
        if trimmedName.count > 50 {
            return false
        }
        
        // Prüfe auf Duplikate (case-insensitive), aber ignoriere den aktuellen Standort
        let trimmedLower = trimmedName.lowercased()
        let otherNames = existingNames.filter { $0.lowercased() != location.name.lowercased() }
        if otherNames.contains(where: { $0.lowercased() == trimmedLower }) {
            return false
        }
        
        return true
    }
    
    private func getErrorMessage() -> String {
        let trimmedName = tempLocationName.trimmingCharacters(in: .whitespaces)
        
        if trimmedName.isEmpty {
            return "Der Standortname darf nicht leer sein."
        }
        
        if trimmedName.count < 2 {
            return "Der Standortname muss mindestens 2 Zeichen lang sein."
        }
        
        if trimmedName.count > 50 {
            return "Der Standortname darf maximal 50 Zeichen lang sein."
        }
        
        // Prüfe auf Duplikate (case-insensitive), aber ignoriere den aktuellen Standort
        let trimmedLower = trimmedName.lowercased()
        let otherNames = existingNames.filter { $0.lowercased() != location.name.lowercased() }
        if otherNames.contains(where: { $0.lowercased() == trimmedLower }) {
            return "Ein Standort mit diesem Namen existiert bereits."
        }
        
        return ""
    }
    
    private func saveLocationName() {
        let trimmedName = tempLocationName.trimmingCharacters(in: .whitespaces)
        
        // Validierung mit Fehlermeldungen
        if trimmedName.isEmpty {
            errorMessage = "Der Standortname darf nicht leer sein."
            showError = true
            return
        }
        
        if trimmedName.count < 2 {
            errorMessage = "Der Standortname muss mindestens 2 Zeichen lang sein."
            showError = true
            return
        }
        
        if trimmedName.count > 50 {
            errorMessage = "Der Standortname darf maximal 50 Zeichen lang sein."
            showError = true
            return
        }
        
        // Prüfe auf Duplikate (case-insensitive), aber ignoriere den aktuellen Standort
        let trimmedLower = trimmedName.lowercased()
        let otherNames = existingNames.filter { $0.lowercased() != location.name.lowercased() }
        if otherNames.contains(where: { $0.lowercased() == trimmedLower }) {
            errorMessage = "Ein Standort mit diesem Namen existiert bereits."
            showError = true
            return
        }
        
        onSave(trimmedName)
    }
}

#Preview {
    LocationNameEditView(
        location: LocationProfile(
            id: "test",
            name: "Test Location",
            adress: "",
            icon: nil,
            isOwn: true,
            isShared: false, // Preview-Location ist nicht geteilt
            owner: nil,
            members: [],
            toilets: [],
            recordID: nil,
            invitationCode: "TEST123"
        ),
        onSave: { _ in },
        onCancel: {},
        existingNames: ["Andere Location", "Test Location 2"]
    )
}
