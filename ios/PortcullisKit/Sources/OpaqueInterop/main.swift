import Foundation
import PortcullisDevice

// Command line used by the Python <-> Swift interop test. One JSON object on stdin, one on stdout.
//   {"cmd":"start","password":"..."}                      -> {"ke1":b64,"state":b64}
//   {"cmd":"finish","state":b64,"ke2":b64,"username":"..","deviceId":"..","fingerprint":hex}
//                                                          -> {"ok":true,"ke3":b64,"sessionKey":b64} | {"ok":false}
//   {"cmd":"context","deviceId":"..","fingerprint":hex}   -> {"context":hex}

func hexData(_ hex: String) -> Data? {
  guard hex.count % 2 == 0 else { return nil }
  var bytes: [UInt8] = []
  var index = hex.startIndex
  while index < hex.endIndex {
    let next = hex.index(index, offsetBy: 2)
    guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
    bytes.append(byte)
    index = next
  }
  return Data(bytes)
}

func emit(_ object: [String: Any]) -> Never {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  FileHandle.standardOutput.write(data + Data("\n".utf8))
  exit(0)
}

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let request = try JSONSerialization.jsonObject(with: input) as? [String: Any],
  let command = request["cmd"] as? String
else { emit(["error": "bad request"]) }

switch command {
case "start":
  let start = try Opaque.start(password: request["password"] as! String)
  emit(["ke1": start.ke1.base64EncodedString(), "state": start.state.base64EncodedString()])
case "finish":
  do {
    let result = try Opaque.finish(
      state: Data(base64Encoded: request["state"] as! String)!,
      ke2: Data(base64Encoded: request["ke2"] as! String)!,
      username: request["username"] as! String,
      deviceId: request["deviceId"] as! String,
      fingerprint: hexData(request["fingerprint"] as! String)!)
    emit(["ok": true, "ke3": result.ke3.base64EncodedString(), "sessionKey": result.sessionKey.base64EncodedString()])
  } catch {
    emit(["ok": false])
  }
case "identity":
  emit(["identity": Opaque.identity(request["username"] as! String)])
case "context":
  let context = try Opaque.context(deviceId: request["deviceId"] as! String, fingerprint: hexData(request["fingerprint"] as! String)!)
  emit(["context": context.map { String(format: "%02x", $0) }.joined()])
default:
  emit(["error": "unknown command"])
}
