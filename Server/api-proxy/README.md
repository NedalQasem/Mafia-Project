# nginx خاص بـ api.mena-gaming.com (يصلّح خطأ 525 وبيفصل لعبة المافيا عن nginx الموقع)

## ليش
عبر Cloudflare، nginx الموقع المشترك (`mena-gaming-nginx-1` على 80/443) بيكمّل مصافحة TLS **للموقع الأول بس**.
لأي اسم ثاني (api، poker) بيرد على Cloudflare بتنبيه TLS رقم 47 فبيطلع **525**. من داخل السيرفر نفس الطلب بينجح، وقياساتي من برّا
مباشرة على الـIP بتنجح كمان، يعني العطل بمصافحة Cloudflare نفسها. Hala Poker حلّها بـ nginx لحاله على 8443 (الموقع الوحيد عليه) وبيشتغل.
هاد نفس الحل لـ api: حاوية nginx صغيرة على منفذ **2053**، وCloudflare بيحوّل `api.mena-gaming.com` إلها بقاعدة Origin Rule.
**ما بنلمس ولا ملف تبع الموقع ولا تبع بوكر.** بلوك api القديم بـ`/opt/mena-gaming/nginx/nginx.conf` بيضل (بس ما بيستعمله حدا).

## قبل أي تعديل: قياس
```bash
for h in mena-gaming.com api.mena-gaming.com poker.mena-gaming.com; do curl -s -o /dev/null -w "$h %{http_code}\n" https://$h/; done
```
المتوقع اليوم: `307` و`525` و`404` (404 من بوكر = شغّال).

## التركيب — [السيرفر]
```bash
scp -r Server/api-proxy root@187.127.79.192:/root/api-proxy        # [جهازك] من مجلد المشروع
ssh root@187.127.79.192
cd /root/api-proxy && docker network ls | grep mena-gaming_default && docker volume ls | grep mena-gaming_certbot_conf
docker compose up -d
docker logs mafia-api-proxy                                         # بدون أخطاء
curl -sk --resolve api.mena-gaming.com:2053:127.0.0.1 https://api.mena-gaming.com:2053/health        # {"ok":true}
curl -sk --resolve api.mena-gaming.com:2053:127.0.0.1 https://api.mena-gaming.com:2053/lk/          # OK من LiveKit
```
إذا اسم الشبكة أو الـvolume غير هيك: `SITE_NETWORK=... CERTBOT_VOLUME=... docker compose up -d`.
إذا `ufw` شغّال وما سمح بالمنفذ: `ufw allow 2053/tcp` (لوحة Hostinger كمان إذا فيها جدار).

## اختبار عبر Cloudflare قبل ما نحوّل أي شي
Cloudflare بيحوّل المنفذ 2053 لنفس الدومين، يعني بدون أي قاعدة:
```bash
curl -s -o /dev/null -w "%{http_code}\n" https://api.mena-gaming.com:2053/health      # لازم 200 (مش 525)
```
إذا طلع 200 فـ Cloudflare بيعدّي مصافحة هالـnginx، والحل أكيد.

## التحويل — [لوحة Cloudflare، منطقة mena-gaming.com]
Rules ← Origin Rules ← **Create rule** (بجانب قاعدة `hala-poker 8443` اللي بتضل كما هي):
- الاسم: `mafia-api 2053`
- If: **Hostname** *equals* `api.mena-gaming.com`
- Then: **Destination Port** → *Rewrite to* `2053`
- Deploy.

ثم قياس الثلاثة أسماء من جديد (بالأمر فوق): لازم `307` و`200`/`404` من api (حسب المسار) و`404` من بوكر.
اختبار اللعبة: `https://api.mena-gaming.com/health` ← `{"ok":true}`، ولوحة `/admin`، وغرفة صوت كبيرة (`/lk/`).

## التراجع (بدقيقة)
- احذف قاعدة `mafia-api 2053` من Cloudflare (بيرجع كل شي كما كان قبل التحويل).
- `cd /root/api-proxy && docker compose down` (ما فيه أي ملف ثاني بالسيرفر تأثر).

## ملاحظات
- الشهادة هي نفس شهادة Let's Encrypt لـ `api.mena-gaming.com` (volume الموقع، قراءة فقط)، والتجديد بيصير بآلية الموقع. الحاوية بتعمل
  `nginx -s reload` كل ٦ ساعات لتلتقط الشهادة الجديدة، فما بتحتاج كرون.
- المنفذ 80 لـ api (تحدّي الشهادة + تحويل http→https) بيضل عند nginx الموقع.
- بعد ما يشتغل: حدّث `~/.claude/portfolio/vps-mena-gaming.md` (جدول المنافذ: 2053 ← `mafia-api-proxy`، وفقرة «Known problem»).
- إذا بدك تعرف السبب الأصلي لاحقاً (بدون ما يأثر على اللعبة): `error_log /dev/stderr info;` بمستوى `/etc/nginx/nginx.conf` الرئيسي
  لنسخة تجريبية من nginx الموقع، وطلب عبر Cloudflare، ثم `docker logs`. مش مطلوب لتشغيل اللعبة.
