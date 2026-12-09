# Захиалга ба хүргэлт

Захиалга зөвхөн `active=true`, баталгаажсан эерэг үлдэгдэлтэй бараанд нээгдэнэ. Үлдэгдэл NULL байвал каталогт харагдах боловч захиалах боломжгүй. Үнэ, хүргэлтийн төлбөр, үлдэгдлийг сервер дахин шалгаж, захиалга үүсэхтэй нэг transaction-д нөөцөлнө. Ижил request ID болон payload-тай retry давхар захиалга үүсгэхгүй.

Админ → Бүтээгдэхүүн → Засах хэсэгт бодит үлдэгдэл оруулна. Захиалгын тохиргоонд хүргэлтийн төлбөр, нөхцөлөө тохируулна. Энэ шинэчлэл онлайн төлбөрийн үйлчилгээ нэмэхгүй.

Захиалгын дараалал: Шинэ → Баталгаажсан → Бэлтгэж байна → Хүргэлтэд гарсан → Хүргэгдсэн. Дуусаагүй захиалгыг цуцлахад үлдэгдэл нэг удаа буцна. Админ үе шат бүрийг гараар шинэчилнэ. Хүрэх хугацаа нь админы оруулсан одооноос тооцсон минут; GPS мэдээлэл биш. Хугацаа өнгөрөхөд хоцорсныг харуулна, автоматаар хүргэгдсэн болгохгүй.

Хэрэглэгчийн 64 тэмдэгт санамсаргүй холбоос URL fragment-д хадгалагдана. Нэр, утас, хаяг, барааны жагсаалт public tracking RPC-д буцдаггүй. Холбоос нь нууц тул тарааж болохгүй. Төхөөрөмжид сүүлийн 30 холбоос хадгалагдана. Хүргэгдсэн захиалгад нэг удаа 1–5 од, 1000 тэмдэгт хүртэл сэтгэгдэл өгнө. Админ захиалгын дэлгэрэнгүйгээс харна.

## Мэдэгдэл

Админ хуудас нээлттэй, нэвтэрсэн үед 10 секунд тутам шинэ захиалга шалгана. Хөтчийн autoplay хязгаарлалтаас шалтгаалан нэвтрэх бүрдээ «Дуут мэдэгдэл асаах» товч дарна. Хөтөч background табыг удаашруулж болно. Хуудсыг хаасан үед утсанд мэдэгдэл авахын тулд Telegram-аа тохируулна.

Админ → Захиалга → Утасны Telegram мэдэгдэл:

1. Telegram-ийн албан ёсны @BotFather дотор /newbot командаар өөрийн bot үүсгэнэ.
2. Bot-оо нээгээд Start дарна. Өөрийн Chat ID-г оруулна (жишээ нь @userinfobot-оос харж болно).
3. Token-оо password талбарт, Chat ID-гаа дараагийн талбарт оруулж мэдэгдлийг асаан хадгална. Token-оо чат, GitHub, config.js-д бичихгүй.
4. Туршилтын мэдэгдэл илгээгээд утсанд ирснийг шалгана. Telegram `sent` төлөв нь Telegram API хүлээн авсныг хэлнэ; утасны notification тохиргооноос мөн хамаарна.

Token Supabase Vault-д хадгалагдана. Public settings болон RPC буцаах утгад token байхгүй. Telegram-д зөвхөн захиалгын дугаар, нийт дүн, админ холбоос явна. Захиалга бүртгэгдэхэд өөрийн хаалттай outbox-д бүртгэнэ. Тусдаа cron 10 секунд тутам илгээж, түр алдааг дахин оролдоно (дээд тал нь 5). HTTP холболт 5 секундийн timeout-тай; нэг удаад 3 мэдэгдэл илгээнэ. Дараалал ихэсвэл мэдэгдэл хүлээгдэнэ. Хоёрдмол network timeout үед provider idempotency байхгүй тул ижил дугаартай мэдэгдэл давтагдаж болно. Захиалга давхар үүсэхгүй. Байнгын 400/401/403/404 алдаа болон 5 удаагийн алдааг `failed` гэж харуулна. Telegram алдаа захиалгыг буцаахгүй; админы жагсаалт үндсэн эх сурвалж хэвээр.

## Deployment ба шалгалт

Одоогийн schema дээр `migrations/03-orders.sql`, дараа нь `migrations/04-notifications.sql` ажиллуулаад клиент файлуудыг deploy хийнэ. 04 нь Supabase Vault, http, pg_cron шаарддаг. Token-ыг нийтийн pg_net queue-д бичихгүй; хаалттай worker дотор Vault-оос уншаад HTTP хүсэлт илгээнэ. Хаалттай хүснэгтүүдэд RLS болон schema/table эрхийн хаалттай. Өмнөх туршилтаар суусан pg_net өргөтгөл ашиглагдахгүй; Supabase-ийн эзэмшдэг queue хүснэгтийн PUBLIC SQL эрхийг postgres өөрчилж чаддаггүй учраас энэ хувилбар http worker ашиглана. Миграцууд бараа, захиалга устгахгүй, бодит үлдэгдэл зохиохгүй. 03 захиалга авах тохиргоог нээнэ; баталгаажаагүй үлдэгдэл хэвээр хориглогдоно.

`cd tests && npm install && npm test` — PGlite дээр schema, эрх, үлдэгдэл, давхар хүсэлт, төлөв, хугацаа, үнэлгээ, Telegram outbox шалгана. Гадаад HTTP/Telegram/Vault/cron adapter-уудыг local test-д орлуулна. jsdom тест нь ETA, үнэлгээ, retry receipt, админы шинэ захиалгын илрүүлэлтийг шалгана. Бодит Telegram хүргэлтийг тохируулсны дараах админы туршилтын мэдэгдлээр шалгана.

## Bank transfer and cash on delivery
Apply migrations/08-bank-transfer.sql before deploying payment.js, store.js, track.js, track.html, content.js, admin.js and orders.css. Configure bank name, IBAN/account and holder under Төлбөрийн тохиргоо; bank transfers remain unavailable until configured/enabled. COD defaults enabled. Existing orders retain their original payment behavior.
An order snapshots bank instructions so changing settings cannot redirect an existing transfer. Customer submits a resized JPEG through a token-scoped RPC (1 MB stored cap, 5 MB input limit). Receipts are stored in a table with RLS and no direct client grants. Only the admin RPC returns image bytes. Order tracking does not expose receipt bytes. Images never mark payments paid. Admin review checks the current receipt ID and state; rejected images can be resubmitted up to 10 times. COD can be marked received after dispatch. Cancellation of a paid order requires manual refund handling; it never silently reverses payment status.
