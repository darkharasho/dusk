import UIKit
import Capacitor

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        window = UIWindow(windowScene: windowScene)
        // `MainViewController`, not the stock bridge: it is where Dusk's plugin is
        // registered. A plugin in the app target is not auto-discovered.
        window?.rootViewController = MainViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)

        #if DEBUG
            // `-dusk-stream-preview <screen>` puts one of the stream's own
            // screens up with no host involved. See `StreamPreview`; none of
            // it is in a release build.
            if let root = window?.rootViewController {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    StreamPreview.present(from: root)
                }
            }
        #endif
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}
