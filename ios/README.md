# كآف AI للآيفون · CAF AI for iPhone

نسخة الآيفون من كآف AI: محادثة بالذكاء الاصطناعي تعمل **على الجوال نفسه بدون إنترنت** عبر محرك llama.cpp (Metal).

- عربي أولًا، بواجهة من اليمين لليسار وبألوان هوية iT CAF.
- متجر نماذج مدمج (Qwen 2.5 / Qwen 3 / Gemma 3) بصيغة GGUF، أو استيراد ملف `.gguf` من «الملفات»، أو تنزيله من رابط.
- محادثات محفوظة، وبثّ للرد كلمة بكلمة، وزر إيقاف، وإعادة توليد، ووضع التفكير لنماذج Qwen 3.
- لا تخرج أي بيانات من الجهاز بعد تنزيل النموذج.

## البناء · Build

يبني GitHub Actions ملف IPA غير موقّع تلقائيًا عند أي تعديل داخل `ios/` (انظر `.github/workflows/ios-ipa.yml`)،
وتجده في صفحة التشغيل تحت **Artifacts ← CAF-AI-iOS**. وقّعه وثبّته بـ Sideloadly أو AltStore.

محليًا على ماك:

```bash
cd ios
curl -L -o llama.zip https://github.com/ggml-org/llama.cpp/releases/download/b6500/llama-b6500-xcframework.zip
unzip llama.zip && mkdir -p Frameworks && mv build-apple/llama.xcframework Frameworks/ && rm -rf llama.zip build-apple
brew install xcodegen && xcodegen generate
open CAFAI.xcodeproj
```

برمجة وتصميم كآف · by CAF — [it-caf.com](https://it-caf.com)
