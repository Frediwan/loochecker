import SwiftUI

struct SettingsMainView: View {
    @ObservedObject var mainViewModel: MainViewModel
    @State private var navigateToProfile = false
    @State private var navigateToLocations = false
    
    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Header
                VStack(spacing: 16) {
                    Text("Einstellungen")
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .foregroundColor(.primary)
                    
                    Text("Verwalte dein Profil und deine privaten Standorte")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 40)
                .padding(.horizontal)
                
                // Navigation Links
                VStack(spacing: 16) {
                    // Standorte Link
                    NavigationLink(destination: LocationsSettingsView(mainViewModel: mainViewModel)) {
                        HStack(spacing: 16) {
                            Image(systemName: "toilet.fill")
                                .font(.title2)
                                .foregroundColor(.blue)
                                .frame(width: 24)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Private Standorte")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Standorte erstellen und verwalten")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color.white)
                        .cornerRadius(12)
                        .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(PlainButtonStyle())
                    
                    // Profil Link
                    NavigationLink(destination: ProfileSettingsView()) {
                        HStack(spacing: 16) {
                            Image(systemName: "person.circle.fill")
                                .font(.title2)
                                .foregroundColor(.blue)
                                .frame(width: 24)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Profil")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Nickname und Profilbild verwalten")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color.white)
                        .cornerRadius(12)
                        .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.horizontal)
                .padding(.top, 40)
                
                Spacer()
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
            .navigationBarHidden(true)
        }
    }
}

#Preview {
    SettingsMainView(mainViewModel: MainViewModel())
}
