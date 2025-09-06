import SwiftUI

struct OnboardingView: View {
    @State private var currentPage = 0
    @State private var showMainApp = false
    
    private let onboardingSteps = [
        OnboardingStep(
            image: "plus.circle.fill",
            title: "Einfach Standorte erstellen",
            description: "Erstelle neue Standorte für deine Toiletten mit nur wenigen Klicks. Organisiere deine Toiletten übersichtlich nach Gebäuden oder Bereichen.",
            color: .blue
        ),
        OnboardingStep(
            image: "toilet.fill",
            title: "Dann Toiletten hinzufügen",
            description: "Füge Toiletten zu deinen Standorten hinzu und verwalte sie einfach. Jede Toilette kann individuell konfiguriert werden.",
            color: .green
        ),
        OnboardingStep(
            image: "person.2.fill",
            title: "Anderen Standorten beitreten",
            description: "Tritt bestehenden Standorten bei und erhalte Zugriff auf deren Toiletten. Perfekt für Büros, Schulen oder öffentliche Einrichtungen.",
            color: .orange
        ),
        OnboardingStep(
            image: "clock.fill",
            title: "Nie wieder vor besetzten Toiletten warten",
            description: "Sieh in Echtzeit, welche Toiletten verfügbar sind. Keine Wartezeiten mehr durch intelligente Status-Updates.",
            color: .purple
        ),
        OnboardingStep(
            image: "exclamationmark.triangle.fill",
            title: "Rechtzeitig \"Kein Papier\" melden",
            description: "Melde schnell und einfach, wenn Papier oder Seife fehlt. So können Probleme sofort behoben werden.",
            color: .red
        ),
        OnboardingStep(
            image: "map.fill",
            title: "Öffentliche Toiletten im Umkreis suchen",
            description: "Finde öffentliche Toiletten in deiner Nähe. Die App zeigt dir alle öffentlichen Toiletten im 3-Kilometer-Radius an.",
            color: .indigo
        )
    ]
    
    var body: some View {
        ZStack {
            // Hintergrund
            LinearGradient(
                gradient: Gradient(colors: [
                    Color("bg-color"),  // bg-color oben
                    Color.white        // Weiß unten
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            
            VStack(spacing: 0) {
                // Onboarding Content
                TabView(selection: $currentPage) {
                    ForEach(0..<onboardingSteps.count, id: \.self) { index in
                        OnboardingStepView(step: onboardingSteps[index])
                            .tag(index)
                    }
                }
                .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                .frame(height: 500)
                
                // Page Indicator
                HStack(spacing: 8) {
                    ForEach(0..<onboardingSteps.count, id: \.self) { index in
                        Circle()
                            .fill(currentPage == index ? Color.blue : Color.gray.opacity(0.3))
                            .frame(width: 8, height: 8)
                            .scaleEffect(currentPage == index ? 1.2 : 1.0)
                            .animation(.easeInOut(duration: 0.2), value: currentPage)
                    }
                }
                .padding(.vertical, 20)
                
                // Navigation Buttons
                HStack(spacing: 20) {
                    if currentPage > 0 {
                        Button("Zurück") {
                            withAnimation {
                                currentPage -= 1
                            }
                        }
                        .foregroundColor(.gray)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.8))
                        .cornerRadius(25)
                        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
                    }
                    
                    Spacer()
                    
                    Button(currentPage == onboardingSteps.count - 1 ? "Los geht's!" : "Weiter") {
                        if currentPage == onboardingSteps.count - 1 {
                            // Onboarding abschließen
                            UserDefaults.standard.set(true, forKey: "hasSeenOnboarding")
                            withAnimation {
                                showMainApp = true
                            }
                        } else {
                            withAnimation {
                                currentPage += 1
                            }
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .cornerRadius(25)
                    .shadow(color: .black.opacity(0.2), radius: 3, x: 0, y: 2)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 40)
            }
        }
        .fullScreenCover(isPresented: $showMainApp) {
            StartView()
        }
    }
}

struct OnboardingStep {
    let image: String
    let title: String
    let description: String
    let color: Color
}

struct OnboardingStepView: View {
    let step: OnboardingStep
    
    var body: some View {
        VStack(spacing: 24) {
            // Loochecker512 Image
            Image("loochecker512")
                .resizable()
                .scaledToFit()
                .frame(height: 60)
                .padding(.bottom, 80)
            
            // Icon
            ZStack {
                Circle()
                    .fill(step.color.opacity(0.1))
                    .frame(width: 120, height: 120)
                
                if step.image == "toilet.fill" {
                    Image(systemName: step.image)
                        .font(.system(size: 50))
                        .foregroundColor(step.color)
                } else {
                    Image(systemName: step.image)
                        .font(.system(size: 50))
                        .foregroundColor(step.color)
                }
            }
            
            // Text Content
            VStack(spacing: 12) {
                Text(step.title)
                    .font(.title2)
                    .fontWeight(.bold)
                    .multilineTextAlignment(.center)
                    .foregroundColor(.primary)
                
                Text(step.description)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .lineSpacing(4)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.horizontal, 30)
    }
}

#Preview {
    OnboardingView()
} 