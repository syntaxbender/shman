# shman

Ubuntu/Debian tabanlı sunucular için Bash kurulum ve yapılandırma araçları.
Komutları repo kökünden `./shman.sh` ile çalıştır. `server` hedefi sunucuda,
`client` hedefi yerel bilgisayarda kullanılır.

## Komutlar ve yardım

```bash
./shman.sh --help
./shman.sh --install server --help
./shman.sh --install server --rollout --help
./shman.sh --install client --help
./shman.sh --user --help
./shman.sh --config server --help
./shman.sh --config client --help
./shman.sh --config server swap --help
```

Yardım komutları `sudo` gerektirmez. Kurulum, kullanıcı oluşturma ve sunucu
yapılandırma komutlarını `sudo` ile çalıştır. İstemci yapılandırmasını yerel
kullanıcıyla çalıştır.

## Kurulum

[Sunucu paket kurulumu](server/install.sh) Bash ve APT gerektirir.
Shman önce paket listesini günceller ve `--base` seçilmemiş olsa bile eksik
`needrestart` ve `date` araçlarını kurar. MySQL seçildiyse parola istemeden önce
`debconf-set-selections` aracını da hazırlar. `--base` ayrıca sistem paketlerini
günceller ve genel sunucu araçlarını yükler. Kurulum seçeneklerini birlikte verebilirsin.

```bash
# Sunucuda örnek paket seçimi
sudo ./shman.sh --install server --base --ssh --firewall

# Yerel bilgisayarda SSH ve FWKnop araçları
sudo ./shman.sh --install client --ssh --fwknop
```

Sunucu seçenekleri `--base`, `--ssh`, `--firewall`, `--fwknop`, `--node` (20.x),
`--postgresql` (17), `--mysql`, `--php`, `--podman`, `--nginx`, `--apache`,
`--certbot`, `--acme-dns-client`, `--forgejo`, `--zram`, `--zsh`, `--fail2ban` ve `--emailwiz`.
`--all` standart kurulum seçeneklerini seçer. ACME-DNS istemcisi, Fail2ban, Emailwiz ve
Rollout kendi seçenekleriyle kurulur.

`--certbot` temiz bir sunucuda yalnızca Certbot'u ve bağımlılıklarını kurar.
`--nginx` veya `--apache` seçildiğinde Certbot kuruluysa ya da aynı komutta
isteniyorsa Shman seçilen sunucunun eklentisini de kurar. Web sunucusunu
önceden kurduysan `--certbot` APT ile kurulu Nginx ve Apache paketlerini
algılar. Nginx TLS dosyaları yalnızca Nginx eklentisiyle birlikte hazırlanır.

```bash
# Nginx ve Certbot'u birlikte kur
sudo ./shman.sh --install server --nginx --certbot

# Alternatif olarak önce Certbot'u, sonra Nginx'i kur
sudo ./shman.sh --install server --certbot
sudo ./shman.sh --install server --nginx
```

`--nginx` temiz kurulumda paketle gelen karşılama sitesini devre dışı bırakır.
Quadlet Services'in varsayılan HTTPS sitesi için `/etc/nginx/ssl/nginx.crt`
ve `/etc/nginx/ssl/nginx.key` dosyalarını sunucuda bir kez oluşturur. Bu
kendi imzalı sertifika yalnızca varsayılan site içindir. Rollout uygulama
alan adlarına ait sertifikaları Certbot ile alır.

`--nginx` TCP/UDP stream modülünü kurar ve ana `stream` bloğunda
`/etc/nginx/stream-conf.d/*.conf` dosyalarını etkinleştirir. Yetkili DNS
sunucusu yayınlarken `sudo ./shman.sh --config server firewall` menüsünden
TCP ve UDP 53'ü birlikte açabilirsin.

### ACME-DNS sunucusunu Quadlet Rollout ile dağıtma

Shman ile host paketlerini, rootless servis hesabını ve güvenlik duvarını
hazırla. Rollout'un webhook sertifikası HTTP-01 ile alınır. Webhook alan adını
sunucuya yönlendir ve TCP 80, 443 ile DNS için TCP ve UDP 53 erişimini sağla.

```bash
sudo ./shman.sh --install server --base --firewall --podman --nginx --certbot
sudo ./shman.sh --user acme-dns --system --subids --linger
sudo ./shman.sh --config server firewall
ip -4 address
```

Rollout'u bir kez kur. `192.0.2.10` yerine DNS trafiğini karşılayan arayüzün
yerel IPv4 adresini kullan. Varsa diğer servis hesaplarını komutun sonuna ekle.

```bash
sudo ./shman.sh --install server --rollout \
  --domain deploy.example.com --email ops@example.com \
  --acme-dns-domain example.com --acme-dns-listen-ip 192.0.2.10 acme-dns
```

Shman parametreleri doğrudan [Quadlet Rollout](https://github.com/syntaxbender/quadlet-rollout)
kurulumuna iletir. Rollout DNS ayarlarını hazırlar. `quadlet-services` deposuna
`DEPLOY_URL`, `DEPLOY_SIGNING_KEY` ve `DEPLOY_STATUS_TOKEN` secret'larını ekle.
`rollout-notify` iş akışını çalıştırdığında Rollout, ACME-DNS konteynerini
ve Nginx TCP/UDP 53 yönlendirmesini dağıtır.

DNS sağlayıcında `ns-acme.example.com` için sunucunun genel IPv4 adresine
bir A kaydı ve `auth.example.com` için `ns-acme.example.com` hedefine bir NS
kaydı oluştur.

### Posta alan adını ACME-DNS'e kaydetme

ACME-DNS çalışmaya başladığında sunucudaki yerel API üzerinden bir kez kaydol.
Shman'ın `--acme-dns-client` seçeneği istemciyi `/usr/local/bin/acme-dns-client`
yoluna kurar.

```bash
sudo ./shman.sh --install server --acme-dns-client
sudo acme-dns-client register -d mail.example.com -s http://127.0.0.1:18081
```

İstemcinin verdiği `_acme-challenge.mail.example.com` CNAME kaydını DNS
sağlayıcına ekle. Kayıt yayıldığında aşağıdaki komutla doğrula.

```bash
sudo acme-dns-client check -d mail.example.com
```

### Emailwiz posta sunucusu

Shman, [Emailwiz](https://github.com/syntaxbender/emailwiz) reposunu geçici bir
dizine klonlar, doğrulanmış `4a0b6f5` sürümünü seçer ve argümanları
doğrudan `emailwiz.sh` betiğine iletir. Çıkış kodunu korur ve klonu temizler.
`--emailwiz` ilk seçenek olmalı. Farklı bir dal, etiket veya commit için hemen
ardından `--emailwiz-ref REF` kullan. Yardım ve önizleme de seçilen sürümden gelir.

```bash
./shman.sh --install server --emailwiz --help
./shman.sh --install server --emailwiz --mode quadlet --user emailwiz \
  --render-dir ./emailwiz-preview
```

Önizleme yalnızca `emailwiz.container` ve `emailwiz.conf` üretir. Git, CA
sertifikaları ve GitHub bağlantısı gerekir. Root veya hazır servis hesabı gerekmez.

| Mod | Emailwiz'in yaptığı işlem |
| --- | --- |
| `host` (varsayılan) | Postfix ve Dovecot'u doğrudan Ubuntu'ya kurar. |
| `quadlet` | Kullanıcı birimini kurar, sağlık kontrolü geçince Nginx Stream dosyasını etkinleştirir. |
| `quadlet-rollout` | Host dosyalarını hazırlar. Servisi ve Nginx tanımını Rollout dağıtır. |

**Host kurulumu.** Ubuntu 22.04 ve üzeri için örnek komut.

```bash
sudo ./shman.sh --install server --emailwiz --mode host --domain example.com
```

**Quadlet hazırlığı.** Her iki Quadlet seçeneğinde Linux hesabını önceden
hazırla. Ayrı bir ana grubu ve `/home/emailwiz` dizini olmalı. Hesabı ve
grubu yalnız bu servise ayır. Aşağıdaki örnekler ACME-DNS kullanır, önce
`mail.example.com` kaydını ve CNAME doğrulamasını tamamla.

```bash
sudo ./shman.sh --install server --podman --nginx --certbot --acme-dns-client
sudo ./shman.sh --user emailwiz --system --subids --linger
sudo ./shman.sh --config server firewall
```

**Kurulum öncesi kontrol.** Her iki Quadlet modunda da otomatik çalışır.
`--check` ile yalnızca denetim yapabilirsin. Rollout için modu
`quadlet-rollout` seç. Bilinen eksikler kurulumu durdurur. `UNKNOWN`,
yerel kuralın belirlenemediği ve elle kontrol gerektiği anlamına gelir.
Sağlayıcının dış firewall'u bu denetimin kapsamı dışındadır.

```bash
sudo ./shman.sh --install server --emailwiz --mode quadlet --user emailwiz \
  --domain example.com --certbot-authenticator dns-acme --check
```

**Bağımsız Quadlet** için erişilebilir bir imaj gerekir.

```bash
sudo ./shman.sh --install server --emailwiz --mode quadlet --user emailwiz \
  --domain example.com --hostname mail.example.com --certbot-authenticator dns-acme
```

**Rollout** kullanıyorsan bağımsız kurulum adımını atla. Önce aşağıdaki
komutla sunucuyu hazırla.

```bash
sudo ./shman.sh --install server --emailwiz --mode quadlet-rollout --user emailwiz \
  --domain example.com --hostname mail.example.com --certbot-authenticator dns-acme
```

`quadlet-services/archive/` altındaki tanımlar pasiftir. Yayın zamanı
`quadlet-containers/emailwiz/.config/containers/systemd/emailwiz.container`
ve `nginx/stream/emailwiz.conf` kökteki etkin dizinlere birlikte taşınır.
`sudo quadlet-rollout user add emailwiz` mevcut Linux hesabını Rollout'a
kaydeder ve son dağıtımı hemen başlatabilir. Host hazırlığı bu komutu çağırmaz.

**Ortak ayarlar**

| Parametre | Kullanım |
| --- | --- |
| `--certbot-authenticator` | `http-01` varsayılan, TCP/80 gerekir. `dns-acme` için önceden kayıtlı `--acme-dns-client /usr/local/bin/acme-dns-client` kullanılabilir. `dns-cloudflare` için `--cloudflare-credentials /root/cloudflare.ini` gerekir (0600). |
| `--cert-dir /dizin` | Var olan `fullchain.pem` ve `privkey.pem` kullanılır. Certbot seçenekleri ile birlikte verilmez. |
| `--with-spamassassin`, `--without-spamassassin` | Gelen posta filtrelemesi varsayılan olarak kapalı. |
| `--with-pop3`, `--without-pop3` | Yalnız POP3S (995) isteğe bağlı, varsayılan kapalı. |
| `--data-dir` | Hostta sanal posta kökü `/var/vmail`. Quadlet'te varsayılan `/home/emailwiz/containers/emailwiz`. Altında `database`, `mailboxes`, `queue`, `dkim` ve `spamassassin` kalıcıdır. |

`--image` varsayılanı `ghcr.io/syntaxbender/emailwiz:latest`, `--port-offset`
varsayılanı `10000`. Nginx varsayılan olarak IPv4 ve IPv6 dinler, istenirse
`--listen-ip 192.0.2.10` ile tek bir IPv4 adresine bağlanır. Bu üç seçenek
bağımsız kurulumda ve dosya üretiminde kullanılabilir. Rollout'ta imajı,
portları ve veri yolunu repodaki dosyalar belirler. POP3S veya veri yolu
değişirse aynı parametrelerle iki dosyayı tekrar üret. Hesap, alt UID/GID
aralıkları ve veri dizini sabit tutulmalı. Otomatik veri taşıma yapılmaz.

**Ağ ve güvenlik.** `--nginx` genel stream altyapısını hazırlar. Bağımsız
modda Emailwiz, Rollout modunda ise Nginx agent'ı mail yönlendirmelerini
yönetir. Firewall izinleri ayrı `--config server firewall` adımında verilir.

TCP 25 sunucular arası SMTP içindir, STARTTLS isteğe bağlıdır ve AUTH kapalıdır.
465 ve 993 doğrudan TLS, 587 zorunlu STARTTLS kullanır. 995'i yalnız
`--with-pop3` ile aç. 110 ve 143 kullanılmaz. Nginx gerçek istemci adresini
PROXY protokolüyle iletir. Quadlet kurulumunda yerel proxy portlarını yalnız
Nginx çalışanına açan firewall seçeneğini etkinleştir. Varsayılan çalışan
`www-data`, yerel hedefler `127.0.0.1` üzerinde 10025, 10465, 10587, 10993
ve isteğe bağlı 10995'tir. Bu portları WAN'a açma.

İsteğe bağlı Fail2ban kurulumu ve yapılandırması ayrı komutlardır.

```bash
sudo ./shman.sh --install server --fail2ban
sudo ./shman.sh --config server emailwiz-fail2ban
```

**Yönetim ve sertifika yenileme.** Quadlet modlarında Emailwiz,
`/usr/local/sbin/emailwizctl` ile çağrıyı servis hesabının konteynerine
iletir. Sanal kutuların her biri ayrı UID/GID alır. Alias aynı kutuyu paylaşır.

```bash
sudo emailwizctl system version
sudo emailwizctl user add info@example.com
sudo emailwizctl user list
```

Quadlet için `/etc/emailwiz/` altında `owner.conf`, `mail.env` ve
`tls/` yerel kalır. Yalnız seçili sertifika ve anahtar konteynere salt
okunur bağlanır. Certbot yenileme kancası eşleşen sertifikayı doğrular ve
çalışan servisi yeniden yükler. Harici sertifikayı değiştirdikten sonra
`sudo /etc/letsencrypt/renewal-hooks/deploy/emailwiz` çalıştır.

### Quadlet Rollout

```bash
sudo ./shman.sh --install server --rollout \
  --domain deploy.example.com --email ops@example.com ccrstack
```

Shman, klonlama için Git veya sistemin CA sertifikaları eksikse önce
`git` ve `ca-certificates` paketlerini kurar. [Quadlet Rollout deposunu](https://github.com/syntaxbender/quadlet-rollout)
geçici bir dizine klonlar ve parametreleri mevcut `install.sh` betiğine iletir.
Varsayılan kaynak v2 commit'i `eddadbf`. Başka bir dal, etiket veya commit için
`--rollout` seçeneğinin hemen ardından `--rollout-ref REF` ver. Rollout'un
`--repo` seçeneği deploy edilecek konfigürasyon reposunu seçer.

Önce host paketlerini, uygulama kullanıcılarını ve firewall kurallarını Shman ile
hazırla. Rollout kurulumu ayrı çalışır ve webhook, TLS ve rollout birimlerini
yönetir. Kurulumdan sonra kayıtları `sudo quadlet-rollout user add` ve
`sudo quadlet-rollout user remove` ile yönetebilirsin.

## Önerilen kurulum sırası

1. Temel paketleri ve kullanacağın servislerin paketlerini kur.
2. Kullanıcıyı ve SSH anahtarını hazırla. Anahtarla giriş yapabildiğini doğrula.
3. SSH ve firewall ayarlarını uygula. Port değiştiriyorsan geçiş boyunca mevcut
   erişimini koru ve yeni portu ayrı bir terminalden dene.
4. İhtiyacın olan servisleri yapılandır. FWKnop kullanacaksan SSH erişimini
   onunla sınırlandırmayı son adımda yap.

## SSH ve kullanıcı kurulumu

1. Yeni bir hesap gerekiyorsa sunucuda `sudo ./shman.sh --user deploy`
   çalıştır. SSH/shell erişimi seçilirse yeni hesap için parola belirlenir.
2. Kullanıcının public key’ini sunucuya ekle. Yeni anahtar üretmek için yerel
   bilgisayarda `./shman.sh --config client ssh-key` çalıştırılabilir.
   Script Ed25519 anahtarlarını `noswap` özellikli tmpfs üzerinde üretir ve
   `ssh-copy-id` ile public key’i uzak hesaba kopyalar. Bunun için çalışan bir
   SSH erişimi gerekir.
3. Sunucuda `sudo ./shman.sh --config server ssh` çalıştır. Virgülle ayrılmış kullanıcı
   listesini ve portu gir. Varsayılan kullanıcı `ubuntu`. Script her kullanıcının
   `authorized_keys` kaydını parmak izi ve yorumuyla doğrulatır, portu kontrol
   eder ve yapılandırmayı `sshd -t` ile sınar. Yalnız public key ile girişe izin
   verir, root, parola ve klavye etkileşimli girişi kapatır, PAM’i açık tutar.

Port değişiyorsa, yeni portu firewall’da aç ve mevcut SSH oturumunu kapatmadan
önce ikinci bir terminalden bağlantıyı dene.

Rootless Podman gibi UID/GID eşlemesi kullanan servisler için sistem hesabını
`sudo ./shman.sh --user mail-user --system --subids` ile oluştur.
`useradd --add-subids-for-system` desteği varsa `/etc/subuid` ve `/etc/subgid`
aralıkları hesap oluşturulurken ayrılır. Mevcut hesapta komut aralıkları kontrol
eder ve korur. Eksik veya geçersiz eşleme varsa hata verir.

Hesabın systemd kullanıcı servislerini oturum açılmadan çalıştırmak için
komuta `--linger` ekle. Shman `loginctl` ile linger'ı açıp durumunu doğrular.

### SSH anahtarını KeePassXC’de saklama

`keepassxc-cli` kuruluysa ve açılmış veritabanları arasında mevcut bir
`.kdbx` dosyası varsa script ana parolayı sorar. Anahtar çiftini
`SSH <anahtar-adı>` kaydına dosya eki olarak ekler. Son aktif veritabanına
öncelik verir ve doğrudan bu dosyaya yazar. KeePassXC arayüzü açık kalabilir.
İşlem sırasında aynı veritabanını arayüzden düzenleme.

Yeni kaydın SSH Agent ayarı da hazırlanır. KeePassXC’de SSH Agent
entegrasyonu açıksa anahtar veritabanı açıldığında yüklenir, kilitlendiğinde
agent’tan kaldırılır. Parolalı SSH anahtarlarında script, kayda eklemek için
anahtar parolasını ayrıca sorar.

CLI veya veritabanı bulunamazsa KeePassXC adımı atlanır. KeePassXC hataları
terminalde gösterilir ve public key sunucuya kopyalanır. KeePassXC adımları
sırayla ilerler. Önce kayıt oluşturulur, ardından private key, public
key ve SSH Agent ayarı eklenir. Bir adım hata verirse sonraki KeePassXC
adımları atlanır.
Başarılı kayıt ve ekler veritabanında kalır. Yeniden başlatma veya unmount,
tmpfs üzerindeki anahtarları siler.

## Firewall ve FWKnop

[firewall.sh](server/config/firewall.sh), seçilen WAN arayüzlerinden gelen trafiği
`INPUT` üzerinden `SHMAN_WAN_IN` zincirine yönlendirir. IPv4 ve IPv6 kuralları
kendi tablolarında tutulur. WAN servis izinleri ve son `DROP` kuralı bu zincirdedir.
Script diğer arayüzlerin `INPUT` kurallarını korur, `FORWARD` ve `OUTPUT` için
ayrı onay ister. IPv6 açma veya kapatma seçimi, seçilen IPv6 WAN arayüzüne
uygulanır. Kalıcılık seçimi yeniden başlatma davranışını belirler.

FWKnop, geçerli bir SPA (Single Packet Authorization) isteğinden sonra kaynak
IPv4 adresine geçici SSH izni verir. Kurulum sırası şöyle:

1. Sunucuda `sudo ./shman.sh --install server --fwknop`, istemcide
   `sudo ./shman.sh --install client --fwknop` çalıştır. Sunucu seçeneği firewall
   kalıcılık bağımlılıklarını da kurar.
2. Sunucuda `sudo ./shman.sh --config server firewall` çalıştır. WAN arayüzünü seç,
   FWKnop UDP portuna (örneğin `62201`) izin ver ve anahtar alışverişi için
   gereken mevcut SSH erişimini açık tut.
3. Sunucuda `sudo ./shman.sh --config server fwknop-prepare` çalıştır. Script sunucu
   GPG anahtarını üretir, public key ile HMAC anahtarını seçilen kullanıcının
   home dizinine yazar. UFW kuruluysa kapatmayı dener.
4. İstemcide `./shman.sh --config client fwknop-exchange` çalıştır. Aynı profil adını
   ve sunucu kullanıcısını gir. SPA UDP portu ve korunacak SSH portu sunucudaki
   seçimlerle aynı olmalı. SSH/SCP üzerinden anahtar alışverişi yapılır ve
   profil `~/.fwknoprc` dosyasına yazılır.
5. Sunucuda `sudo ./shman.sh --config server fwknop-finalize` çalıştır. Aynı profil,
   sunucu kullanıcısı, IPv4 WAN arayüzü, SPA portu ve SSH portunu seç.
   Finalize önce WAN yönlendirmesini ve SPA iznini doğrular. Servis çalışınca
   onayla yalnızca Shman’ın kalıcı WAN SSH izinlerini IPv4 ve IPv6’da kaldırır.
   Geçici IPv4 izni `SHMAN_WAN_IN` zincirine eklenir. Varsayılan süre 60
   saniyedir ve izin diske kaydedilmez.
   Finalize, kalan IPv4 ve kullanılabiliyorsa IPv6 kurallarını kalıcılaştırır.

Zincirleri sunucuda, yeni bağlantıyı istemcide kontrol et.

```bash
# Sunucu
sudo iptables -S INPUT
sudo iptables -S SHMAN_WAN_IN

# İstemci — değerleri kendi profilinle değiştir
fwknop -n my-profile -vv
ssh -4 -p 22 deploy@server.example.com
```

Eski bir firewall kurulumunu güncelliyorsan önce güncel `firewall.sh`, sonra
finalize çalıştır. Firewall scriptini daha sonra yeniden çalıştırırken WAN
SSH iznini yeniden açmayı seçersen FWKnop dışından SSH erişimi tekrar açılır.

## Diğer yapılandırmalar

Tablodaki özellikleri `sudo ./shman.sh --config server ÖZELLİK` ile çalıştır.
Seçenekleri görmek için komutun sonuna `--help` ekle.

| Özellik | Komut adı | Ne yapar? |
| --- | --- | --- |
| PHP-FPM | [`php-pool`](server/config/php_pool.sh) | Kullanıcıya özel pool ve Unix socket oluşturur, config’i doğrular ve servisi yeniden yükler. |
| Node.js | [`node-service`](server/config/node_service.sh) | Bir npm komutu için systemd unit’i kurar. Servisi başlatma ve etkinleştirme ayrı adımlardır. |
| Nginx reverse proxy | [`nginx-site`](server/config/nginx_site.sh) | Domain ve upstream adresinden vhost oluşturur. TLS, WebSocket ve `www` yönlendirmesi seçenekleri var. |
| Nginx varsayılan site | [`nginx-default`](server/config/nginx_default.sh) | Varsayılan siteyi ve fallback TLS sertifikasını hazırlar. |
| TLS sertifikası | [`certificate`](server/config/certificate.sh) | Certbot ile Nginx veya Apache eklentisini kullanarak sertifika alır veya yeniler. |
| Forgejo | [`forgejo`](server/config/forgejo.sh) | SQLite ile uygulama ayarını, systemd servisini ve Nginx reverse proxy’yi hazırlar. |
| Disk swap | [`swap`](server/config/swap.sh) | `--size` ile verilen MB boyutunda `/swapfile` oluşturur ve `/etc/fstab` kaydını ekler. |
| ZRAM | [`zram`](server/config/zram.sh) | Sıkıştırılmış RAM swap’ini, initramfs modül listesini ve swappiness değerini ayarlar. |
| Zsh | [`zsh`](server/config/zsh.sh) | Oh My Zsh’i kurar, Powerlevel10k temasını ve `git`, `fzf`, `zsh-autosuggestions`, `zsh-syntax-highlighting` eklentilerini etkinleştirir. |
| OCI / VM | [`oci`](server/config/oci.sh) | VM servislerini, otomatik APT güncellemelerini ve Snap başlatma biçimini düzenler. |

Zsh oturumunda etkin eklentileri `omz plugin list --enabled` ile görebilirsin.
Eklenti açıp kapatmak için `omz plugin enable <eklenti>` ve
`omz plugin disable <eklenti>` komutlarını kullan.
