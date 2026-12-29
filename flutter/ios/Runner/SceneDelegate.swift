import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    (UIApplication.shared.delegate as? AppDelegate)?.sceneWillConnect(
      window: window, launchURL: connectionOptions.urlContexts.first?.url)
  }

  // Sense Remote (#198): the panel heartbeat runs only while the app is in front.
  func sceneDidBecomeActive(_ scene: UIScene) {
    sense_ios_front(true)
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    sense_ios_front(false)
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
    for context in URLContexts {
      _ = appDelegate.application(UIApplication.shared, open: context.url, options: [:])
    }
  }
}
