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

[Sunucu installer’ı](server/install.sh) Bash, APT ve `needrestart` gerektirir.
`needrestart` eksikse önce `sudo apt-get update` ve `sudo apt-get install needrestart` çalıştır.
İhtiyaç duyduğun kurulum seçeneklerini birlikte verebilirsin.

```bash
# Sunucuda örnek paket seçimi
sudo ./shman.sh --install server --base --ssh --firewall

# Yerel bilgisayarda SSH ve FWKnop araçları
sudo ./shman.sh --install client --ssh --fwknop
```

Sunucu seçenekleri `--base`, `--ssh`, `--firewall`, `--fwknop`, `--node` (20.x),
`--postgresql` (17), `--mysql`, `--php`, `--podman`, `--nginx`, `--apache`,
`--certbot`, `--acme-dns-client`, `--forgejo`, `--zram`, `--zsh` ve `--emailwiz`.
`--all` standart kurulum seçeneklerini seçer. ACME-DNS istemcisi, Emailwiz ve
Rollout kendi seçenekleriyle kurulur.

`--nginx` temiz kurulumda paketle gelen karşılama sitesini devre dışı bırakır.
Quadlet Services'in varsayılan HTTPS sitesi için `/etc/nginx/ssl/nginx.crt`
ve `/etc/nginx/ssl/nginx.key` dosyalarını sunucuda bir kez oluşturur. Bu
kendi imzalı sertifika yalnızca varsayılan site içindir. Rollout uygulama
alan adlarına ait sertifikaları Certbot ile alır.

`--nginx` TCP/UDP stream modülünü kurar ve ana `stream` bloğunda
`/etc/nginx/stream-conf.d/*.conf` dosyalarını etkinleştirir. Yetkili DNS
sunucusu yayınlarken `sudo ./shman.sh --config server firewall` menüsünden
TCP ve UDP 53'ü birlikte açabilirsin.

### Rootless ACME-DNS ve Nginx

Sunucuda ilk Quadlet dağıtımından önce ACME-DNS hesabını ve ayarlarını hazırla.
`--listen-ip` için `ip -4 address` çıktısında görünen, gelen DNS trafiğini
karşılayan arayüzün adresini kullan. NAT arkasında bu adres özel IP olabilir.

```bash
sudo ./shman.sh --install server --podman --nginx --certbot --acme-dns-client
sudo ./shman.sh --user acme-dns --system --subids --linger
sudo ./shman.sh --config server acme-dns --domain example.com --listen-ip 192.0.2.10
```

Shman, [Quadlet Services şablonunu](https://github.com/syntaxbender/quadlet-services/blob/7758dfc60e146947675348149b44cf129d9fc53e/nginx/stream/acme-dns.conf.example)
indirir, SHA-256 değerini doğrular ve şu dosyaları sunucuda hazırlar.

| Dosya | İçerik |
| --- | --- |
| `/etc/nginx/stream-conf.d/acme-dns.conf` | Seçilen IPv4 adresinde TCP ve UDP 53’ten `127.0.0.1:1053` adresine yönlendirme |
| `~acme-dns/containers/acme-dns/acme-dns.env` | Quadlet’in kullandığı DNS bölgesi, ad sunucusu ve SOA sorumlu adresi |

`example.com` için varsayılan değerler `auth.example.com`, `ns-acme.example.com`
ve `postmaster.example.com`. Bunları sırasıyla `--zone`, `--nsname` ve
`--nsadmin` ile değiştirebilirsin. Ortam dosyası değiştiğinde Shman daha önce
dağıtılmış ACME-DNS servisini kendi hesabıyla yeniden başlatır.

DNS sağlayıcında `ns-acme.example.com` için sunucunun genel IPv4 adresine
bir A kaydı ve `auth.example.com` için `ns-acme.example.com` hedefine bir NS
kaydı oluştur. Sunucu ve sağlayıcı güvenlik duvarlarında TCP ve UDP 53 açık
olmalı. Rollout'a `acme-dns` kullanıcısını ekle ve Quadlet dağıtımını çalıştır.

### Posta alan adını ACME-DNS'e kaydetme

ACME-DNS çalışmaya başladığında sunucudaki yerel API üzerinden bir kez kaydol.
Shman'ın `--acme-dns-client` seçeneği istemciyi `/usr/local/bin/acme-dns-client`
yoluna kurar.

```bash
sudo acme-dns-client register -d mail.example.com -s http://127.0.0.1:18081
```

İstemcinin verdiği `_acme-challenge.mail.example.com` CNAME kaydını DNS
sağlayıcına ekle. Kayıt yayıldığında aşağıdaki komutla doğrula.

```bash
sudo acme-dns-client check -d mail.example.com
```

### Emailwiz posta sunucusu

Önce `/etc/mailname` dosyasına ilk posta alan adını (örneğin `example.com`)
yaz ve `mail.example.com` DNS kaydını sunucuya yönlendir. Ardından iki kurulum
yönteminden birini seç.

```bash
# HTTP-01 (varsayılan, TCP/80 erişimi gerekir)
sudo ./shman.sh --install server --emailwiz

# DNS-01 (yukarıdaki ACME-DNS kayıt ve CNAME kontrolünden sonra)
sudo ./shman.sh --install server --emailwiz --certbot-authenticator dns-acme
```

Shman [Emailwiz deposunu](https://github.com/syntaxbender/emailwiz) geçici bir
dizine klonlar ve kendi kurulum scriptini çalıştırır. Emailwiz, Postfix,
Dovecot ve OpenDKIM’i kurup yapılandırır. Alan adları ve posta kutuları
kurulumdan sonra `emailwizctl` ile yönetilir.

Emailwiz için Ubuntu 22.04 veya üstü gerekir. `--certbot-authenticator`
yalnızca Emailwiz'in posta sertifikası için geçerlidir.
Shman WAN firewall’u aktifse kullanacağın posta portlarını da
`sudo ./shman.sh --config server firewall` üzerinden aç.

### Quadlet Rollout

```bash
sudo ./shman.sh --install server --rollout \
  --domain deploy.example.com --email ops@example.com ccrstack acme-dns
```

Shman, [quadlet-rollout deposunu](https://github.com/syntaxbender/quadlet-rollout)
geçici bir dizine klonlar ve parametreleri mevcut `install.sh` betiğine iletir.
Varsayılan kaynak v2 commit'i `b99045a`. Başka bir dal, etiket veya commit için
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
