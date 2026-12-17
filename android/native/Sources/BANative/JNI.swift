import CJNI
import Foundation

/// The one JNI entry point: `Native.call(method, argument)` in Kotlin. Arguments and results are
/// UTF-8 JSON in byte arrays (not jstring: JNI's "modified UTF-8" differs from UTF-8 for emoji),
/// so the Kotlin side needs no per-function JNI glue. Errors come back as {"error": "..."}.
@_cdecl("Java_dev_llmat_badmintonanalysis_engine_Native_call")
public func Java_Native_call(_ env: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ method: jstring, _ arg: jbyteArray?) -> jbyteArray? {
    let jni = env.pointee!.pointee
    let chars = jni.GetStringUTFChars(env, method, nil)!
    let name = String(cString: chars)
    jni.ReleaseStringUTFChars(env, method, chars)
    var input = Data()
    if let arg {
        let n = Int(jni.GetArrayLength(env, arg))
        input = Data(count: n)
        if n > 0 { input.withUnsafeMutableBytes { jni.GetByteArrayRegion(env, arg, 0, jsize(n), $0.baseAddress!.assumingMemoryBound(to: jbyte.self)) } }
    }
    let out = Bridge.call(name, input)
    guard let arr = jni.NewByteArray(env, jsize(out.count)) else { return nil }
    if !out.isEmpty { out.withUnsafeBytes { jni.SetByteArrayRegion(env, arr, 0, jsize(out.count), $0.baseAddress!.assumingMemoryBound(to: jbyte.self)) } }
    return arr
}
