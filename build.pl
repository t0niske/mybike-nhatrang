#!/usr/bin/perl
# Генератор статического сайта MYBIKE.  Запуск:  perl build.pl
# Результат — папка docs/ (готова для GitHub Pages / любого хостинга).
use strict;
use warnings;
use utf8;
use FindBin qw($Bin);
use File::Path qw(make_path remove_tree);
use File::Copy qw(copy);
use File::Find;
use JSON::PP;
use POSIX qw(strftime ceil);
use List::Util qw(min);
use Digest::MD5;
binmode STDOUT, q{:encoding(UTF-8)};

our (%SITE, @INCLUDED, @COMPARE, @STEPS, @REVIEWS, @FAQ_MAIN, @BIKES, @CATEGORIES, @PAGES, @DELIVERY);
for my $f (qw(site bikes categories pages)) {
  my $r = do "$Bin/data/$f.pl";
  die "data/$f.pl: $@" if $@;
  die "data/$f.pl: $!" unless defined $r;
}

# Данные из админки: GitHub Actions выгружает их из базы в data/remote.json (или файл скачан в «Публикация»).
# Если файла нет — сайт собирается из data/*.pl.
if (-f "$Bin/data/remote.json" && !$ENV{NO_REMOTE}) {
  open my $rf, '<:raw', "$Bin/data/remote.json" or die "remote.json: $!";
  my $raw = do { local $/; <$rf> }; close $rf;
  apply_remote(JSON::PP->new->utf8->decode($raw));
  print "Контент и цены взяты из data/remote.json\n";
}

# удалённые страницы подборок: не вернутся, даже если остались в базе админки
my %REMOVED = map { $_ => 1 } qw(arenda-bajka-deshevo);
@CATEGORIES = grep { !$REMOVED{$_->{slug}} } @CATEGORIES;

sub tuples { my ($list, @k) = @_; [ map { my $o = $_; ref $o eq 'ARRAY' ? $o : [ map { $o->{$_} // '' } @k ] } @{ $list || [] } ] }
sub apply_remote {
  my $r = shift; my $c = $r->{content} || {};
  if ($r->{bikes} && @{ $r->{bikes} }) {
    @BIKES = map {
      my %b = %$_; $b{slug} = delete $b{id}; $b{group} = delete $b{grp};
      $b{$_} = $b{$_} ? 1 : 0 for qw(abs popular);
      $b{$_} ||= [] for qw(tags about pros);
      \%b
    } grep { !defined $_->{visible} || $_->{visible} } @{ $r->{bikes} };
  }
  if ($c->{site}) { for my $k (keys %{ $c->{site} }) { my $v = $c->{site}{$k}; $SITE{$k} = $v if defined $v && $v ne '' } }
  @REVIEWS  = @{ tuples($c->{reviews},  qw(name city text)) }  if $c->{reviews};
  @FAQ_MAIN = @{ tuples($c->{faq_main}, qw(q a)) }             if $c->{faq_main};
  @INCLUDED = @{ tuples($c->{included}, qw(icon title text)) } if $c->{included};
  @COMPARE  = @{ tuples($c->{compare},  qw(row us them)) }     if $c->{compare};
  @DELIVERY = @{ tuples($c->{delivery}, qw(place price time)) } if $c->{delivery};
  @STEPS    = @{ tuples($c->{steps},    qw(title text)) }      if $c->{steps};
  @CATEGORIES = map { my %x = %$_; $x{sections} = tuples($x{sections}, qw(h2 html)); $x{faq} = tuples($x{faq}, qw(q a)); \%x } @{ $c->{categories} } if $c->{categories};
  @PAGES = map {
    my %x = %$_; $x{faq} = tuples($x{faq}, qw(q a)); delete $x{faq} unless @{ $x{faq} }; $x{noindex} = $x{noindex} ? 1 : 0; \%x
  } @{ $c->{pages} } if $c->{pages};
}

my $OUT   = "$Bin/docs";
my $B     = $ENV{BASE} // $SITE{base};
$SITE{url} = $ENV{SITE_URL} if $ENV{SITE_URL};
my $PREVIEW = $ENV{PREVIEW};   # 1 = тестовая копия: noindex на всех страницах
my $TODAY = strftime('%Y-%m-%d', localtime);
my $CARD_DAYS = 7;   # срок по умолчанию в карточках байков и в ползунке «для всех»
my $MAX_DAYS  = 365; # потолок срока в карточке (дольше года — договорная аренда)
my $VER   = src_hash();   # версия CSS/JS меняется только при изменении файлов
my @SITEMAP;
my $JSON  = JSON::PP->new->canonical->pretty(0);
my %BIKE  = map { $_->{slug} => $_ } @BIKES;

my %GROUP = (
  '50'  => ['50 см³', 'Без прав'],
  'e'   => ['Электро', ''],
  '125' => ['110–125 см³', ''],
  '150' => ['150–160 см³', ''],
  '300' => ['300+ см³', ''],
  'moto'=> ['Мотоциклы', ''],
);
my @GROUP_ORDER = qw(50 e 125 150 300 moto);

# ------------------------------------------------------------ helpers
sub esc { my $s = shift // ''; $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g; $s }
sub u   { "$B" . shift }
sub abs_url { $SITE{url} . shift }
sub fill {
  my $s = shift;
  $s =~ s/\{base\}/$B/g;
  $s =~ s/\{(phone|telegram|whatsapp|email|address|lat|lng)\}/$SITE{$1}/g;
  $s =~ s/\{table:delivery\}/delivery_table()/ge;
  $s;
}
sub strip { my $s = shift; $s =~ s/<[^>]+>//g; $s =~ s/\{base\}//g; $s }
sub num { my $n = int($_[0] + 0.5); 1 while $n =~ s/^(\d+)(\d{3})/$1\x{a0}$2/; $n }
sub vnd { num(shift) . "\x{a0}₫" }
sub rub { '≈' . "\x{a0}" . num(ceil($_[0] / $SITE{rub_rate} / 10) * 10) . "\x{a0}₽" }
# три ступени цены за день: 1–6 дней, от 7 дней, от 30 дней (цена месяца / 30); итог = цена за день × дни
sub rate { my ($b, $d) = @_; $d >= 30 ? $b->{pm} / 30 : $d >= 7 ? $b->{p7} : $b->{p1} }
sub cost { my ($b, $d) = @_; rate($b, $d) * $d }
sub r100 { int($_[0] / 100 + 0.5) * 100 }
sub lic_label { my $l = shift; $l eq 'none' ? 'Без прав' : $l eq 'A1' ? 'Права A1 / A' : 'Права A' }
sub lic_text {
  my $b = shift;
  return "Права не нужны: $b->{name} относится к мопедам (до 50 см³ / до 50 км/ч). Достаточно быть старше 16 лет." if $b->{license} eq 'none';
  return "Нужны национальные права категории A1 или A и международное водительское удостоверение (МВУ)." if $b->{license} eq 'A1';
  return "Нужны национальные права категории A и международное водительское удостоверение (МВУ).";
}
sub cc_label { my $b = shift; $b->{cc} ? "$b->{cc} см³" : 'Электро' }
# в поле img можно указать несколько фото через запятую или пробел: первое — главное, остальные — в галерее страницы байка
# фото байка: поле img (несколько через запятую); если пусто или заглушка — файлы src/assets/img/bikes/<slug>.jpg, <slug>-2.jpg, <slug>-3.jpg …
sub photos {
  my $b = shift; my @p = grep { length && $_ ne 'placeholder.png' } split /[\s,]+/, $b->{img} // '';
  return @p if @p;
  my $dir = "$Bin/src/assets/img/bikes";
  return ("$b->{slug}.jpg", grep { -f "$dir/$_" } map { "$b->{slug}-$_.jpg" } 2..8) if $b->{slug} && -f "$dir/$b->{slug}.jpg";
  ('placeholder.png');
}
sub img { (photos(shift))[0] }
sub photo_url { my $i = shift; $i =~ m{^https?://} ? $i : u('/assets/img/bikes/' . $i) }
sub img_url { photo_url(img(shift)) }
sub img_abs { my $i = img(shift); $i =~ m{^https?://} ? $i : abs_url('/assets/img/bikes/' . $i) }
sub src_hash {
  my $ctx = Digest::MD5->new;
  find({ no_chdir=>1, wanted=>sub { return unless -f $_ && /\.(css|js|html)$/; open my $fh, '<:raw', $_ or return; $ctx->addfile($fh) } }, "$Bin/src");
  substr($ctx->hexdigest, 0, 10);
}
sub min_p { my @b = @_; my ($m) = sort { $a <=> $b } map { $_->{p7} } @b; $m }

# типографика HTML: короткие слова (предлоги, союзы, числа) не висят в конце строки,
# тире не переносится в начало новой строки; теги, script и style не трогаем
sub typo {
  my @parts = split /(<script\b.*?<\/script>|<style\b.*?<\/style>|<[^>]*>)/s, shift;
  for (@parts) {
    next if /^</;
    s/(?<![\p{L}\d])(?!(?:ли|же|бы)\b)(\p{L}{1,2}|\d{1,3}) (?=\S)/$1\x{a0}/g;
    s/ (—|–)/\x{a0}$1/g;
  }
  # точка в конце текстового блока (перед закрывающим тегом или <br>) не ставится нигде на сайте;
  # многоточие и сокращения («и т. д.», «см.», «г.») не трогаем
  for my $i (0 .. $#parts - 1) {
    next if $parts[$i] =~ /^</;
    my $j = $i + 1; $j++ while $j < $#parts && $parts[$j] eq '';
    next unless $parts[$j] =~ m{^<(?:/|br\b)};
    next if $parts[$i] =~ /(?:\.\.|(?<![\p{L}])(?:т\.\s?[дпе]|др|пр|см|г|гг|ул|руб|тыс|млн|н\.\s?э|л\.\s?с)\.)\s*$/;
    $parts[$i] =~ s/(?<=[\p{L}\d»)\x{a0}"%³])\.(\s*)$/$1/;
    # «…<a>ссылка</a>.» — точка отдельным кусочком после закрывающего тега
    my $k = $i - 1; $k-- while $k > 0 && $parts[$k] eq '';
    $parts[$i] =~ s/^\.(\s*)$/$1/ if $k >= 0 && $parts[$k] =~ m{^</(?:a|b|strong|em|i|span|small)>$};
  }
  join '', @parts;
}

sub write_file {
  my ($path, $content) = @_;
  my $full = "$OUT$path";
  $full .= 'index.html' if $full =~ m{/$};
  $content = typo($content) if $full =~ /\.html$/;
  (my $dir = $full) =~ s{/[^/]+$}{};
  make_path($dir);
  open my $fh, '>:encoding(UTF-8)', $full or die "$full: $!";
  print $fh $content;
  close $fh;
}

# ------------------------------------------------------------ icons
my %IC = (
  check   => '<path d="M20 6 9 17l-5-5"/>',
  arrow   => '<path d="M5 12h14M13 5l7 7-7 7"/>',
  chev    => '<path d="m6 9 6 6 6-6"/>',
  search  => '<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>',
  calendar=> '<rect x="3" y="4" width="18" height="18" rx="2"/><path d="M16 2v4M8 2v4M3 10h18"/>',
  key     => '<circle cx="7.5" cy="15.5" r="5"/><path d="m11 12 9.5-9.5M17 6l3 3M14.5 8.5l2 2"/>',
  shield  => '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/><path d="m9 12 2 2 4-4"/>',
  passport=> '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="9" cy="11" r="2"/><path d="M15 10h3M15 14h3M6 16c.5-1.5 1.7-2 3-2s2.5.5 3 2"/>',
  truck   => '<path d="M2 6h12v10H2zM14 9h4l3 3v4h-7"/><circle cx="6.5" cy="17.5" r="2"/><circle cx="17.5" cy="17.5" r="2"/>',
  helmet  => '<path d="M3 16a9 9 0 0 1 18 0v2H3z"/><path d="M12 7v5h9"/>',
  rain    => '<path d="M22 12a10 10 0 0 0-20 0z"/><path d="M12 12v7a2 2 0 0 0 4 0"/>',
  wrench  => '<path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.8-3.8a6 6 0 0 1-7.9 7.9l-6.9 6.9a2.1 2.1 0 0 1-3-3l6.9-6.9a6 6 0 0 1 7.9-7.9z"/>',
  chat    => '<path d="M21 12a8 8 0 0 1-11.6 7.1L3 21l1.9-6.4A8 8 0 1 1 21 12z"/>',
  card    => '<rect x="2" y="5" width="20" height="14" rx="2"/><path d="M2 10h20"/>',
  bolt    => '<path d="M13 2 3 14h9l-1 8 10-12h-9z"/>',
  coin    => '<circle cx="12" cy="12" r="9"/><path d="M14.5 9.2A2.6 2.6 0 0 0 12 7.8c-1.4 0-2.5.8-2.5 2s1 1.7 2.5 2 2.5.8 2.5 2-1.1 2-2.5 2a2.6 2.6 0 0 1-2.5-1.5M12 6v1.8M12 16.2V18"/>',
  pin     => '<path d="M12 22s7-6.2 7-12a7 7 0 0 0-14 0c0 5.8 7 12 7 12z"/><circle cx="12" cy="10" r="2.5"/>',
  clock   => '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  gauge   => '<path d="m12 14 4-4"/><path d="M3.3 19a9 9 0 1 1 17.4 0"/>',
  users   => '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20a6.5 6.5 0 0 1 13 0M16 4.5a3.5 3.5 0 0 1 0 7M18 14a6 6 0 0 1 3.5 6"/>',
  fuel    => '<path d="M3 22h11M4 9h9M13 22V4a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v18M13 13h2a2 2 0 0 1 2 2v2a2 2 0 0 0 4 0V9.8a2 2 0 0 0-.6-1.4L18 5"/>',
  scooter => '<circle cx="5.5" cy="17.5" r="2.5"/><circle cx="18.5" cy="17.5" r="2.5"/><path d="M8 17.5h7.5l2.5-7h-3M14 5h2.5l1.5 5.5M5.5 15l2-4H13"/>',
  moto    => '<circle cx="5" cy="16" r="3"/><circle cx="19" cy="16" r="3"/><path d="M8 16h5l3-6h-4l-2 3H5M15 6h2l2 10"/>',
  nolicense=> '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 3l18 18"/>',
  calendarm=> '<rect x="3" y="4" width="18" height="18" rx="2"/><path d="M16 2v4M8 2v4M3 10h18M8 14h2M14 14h2M8 18h2"/>',
  phone   => '<path d="M22 16.9v3a2 2 0 0 1-2.2 2 19.8 19.8 0 0 1-8.6-3.1 19.5 19.5 0 0 1-6-6A19.8 19.8 0 0 1 2.1 4.2 2 2 0 0 1 4.1 2h3a2 2 0 0 1 2 1.7c.1.9.4 1.8.7 2.7a2 2 0 0 1-.5 2.1L8 9.8a16 16 0 0 0 6 6l1.3-1.3a2 2 0 0 1 2.1-.4c.9.3 1.8.6 2.7.7a2 2 0 0 1 1.7 2z"/>',
  mail    => '<rect x="2" y="4" width="20" height="16" rx="2"/><path d="m22 7-10 6L2 7"/>',
  menu    => '<path d="M3 6h18M3 12h18M3 18h18"/>',
  sliders => '<path d="M3 7h9M18 7h3M3 17h3M12 17h9"/><circle cx="15" cy="7" r="3"/><circle cx="9" cy="17" r="3"/>',
  close   => '<path d="M18 6 6 18M6 6l12 12"/>',
  star    => '<path d="m12 2 3.1 6.3 6.9 1-5 4.9 1.2 6.8L12 17.8 5.8 21l1.2-6.8-5-4.9 6.9-1z"/>',
);
my %ICF = (  # заливные иконки брендов
  coinf => '<path d="M12,0C5.383,0,0,5.383,0,12c.603,15.898,23.4,15.894,24,0,0-6.617-5.383-12-12-12Zm1,17v1c-.005,1.308-1.995,1.307-2,0v-1h-.268c-1.067,0-2.063-.574-2.598-1.499-.277-.479-.113-1.09,.364-1.366,.479-.279,1.091-.113,1.366,.364,.179,.31,.511,.501,.867,.501h2.268c.997,.065,1.443-1.55,.356-1.76l-3.041-.507c-3.502-.649-2.748-5.753,.685-5.733v-1c.006-1.308,1.995-1.307,2,0v1h.268c1.067,0,2.063,.575,2.598,1.5,.277,.478,.113,1.089-.364,1.366-.48,.277-1.091,.113-1.366-.365-.179-.309-.511-.5-.867-.5h-2.268c-.997-.065-1.442,1.55-.356,1.76l3.041,.507c3.502,.649,2.748,5.753-.685,5.733Z"/>',
  shieldf => '<path d="M18.581,2.14,12.316.051a1,1,0,0,0-.632,0L5.419,2.14A4.993,4.993,0,0,0,2,6.883V12c0,7.563,9.2,11.74,9.594,11.914a1,1,0,0,0,.812,0C12.8,23.74,22,19.563,22,12V6.883A4.993,4.993,0,0,0,18.581,2.14ZM16.718,9.717l-4.272,4.272a1.873,1.873,0,0,1-1.335.553h-.033a1.872,1.872,0,0,1-1.345-.6l-2.306-2.4A1,1,0,1,1,8.868,10.16L11.112,12.5,15.3,8.3a1,1,0,0,1,1.414,1.414Z"/>',
  wrenchf => '<path d="m23.737,5.48c-.131-.457-1.126-1.18-1.946-.36-.82.82-3.316,3.316-3.316,3.316-.787.787-2.074.764-2.853-.036-.799-.779-.824-2.067-.037-2.854,0,0,2.496-2.496,3.316-3.316.82-.82.097-1.815-.36-1.946-.748-.214-1.523-.308-2.317-.279-3.773.134-6.953,3.199-7.207,6.965-.045.665-.005,1.317.117,1.95.182.94-.163,1.905-.84,2.583L.87,18.906c-1.162,1.163-1.155,3.059-.007,4.231,1.172,1.149,3.068,1.156,4.231-.006l7.424-7.404c.677-.677,1.642-1.022,2.583-.84.633.122,1.285.162,1.95.117,3.767-.254,6.831-3.434,6.965-7.207.028-.794-.065-1.569-.279-2.317Z"/>',
  telegram => '<path d="M9.8 15.6 9.6 19c.4 0 .6-.2.8-.4l2-1.9 4.1 3c.8.4 1.3.2 1.5-.7L20.9 5c.3-1.2-.4-1.6-1.2-1.3L2.9 10.2c-1.1.4-1.1 1.1-.2 1.4l4.3 1.3 9.9-6.3c.5-.3.9-.1.6.2z"/>',
  whatsapp => '<path d="M12 2a10 10 0 0 0-8.6 15.1L2 22l5-1.3A10 10 0 1 0 12 2zm5.3 14.1c-.2.6-1.3 1.2-1.8 1.2-.5.1-1 .1-3.3-.8-2.8-1.1-4.5-3.9-4.7-4.1-.1-.2-1.1-1.5-1.1-2.8s.7-2 1-2.3c.2-.3.5-.3.7-.3h.5c.2 0 .4 0 .6.5l.8 2c.1.2.1.4 0 .5l-.3.5-.4.4c-.1.1-.3.3-.1.6.2.3.7 1.2 1.6 1.9 1.1 1 2 1.3 2.3 1.4.3.1.4.1.6-.1l.8-1c.2-.3.4-.2.6-.1l1.9.9c.3.1.5.2.5.3.1.1.1.6-.1 1.2z"/>',
  vk       => '<path d="M13.2 18c-6.1 0-9.6-4.2-9.7-11.2h3c.1 5.1 2.4 7.3 4.2 7.8V6.8h2.9v4.4c1.8-.2 3.6-2.2 4.3-4.4h2.8a8.5 8.5 0 0 1-3.9 5.6 8.8 8.8 0 0 1 4.6 5.6h-3.2c-.7-2.2-2.4-3.9-4.6-4.1V18z"/>',
);
sub icon {
  my ($n, $cls) = @_;
  $cls = $cls ? qq{ class="$cls"} : '';
  return qq{<svg$cls viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">$ICF{$n}</svg>} if $ICF{$n};
  qq{<svg$cls viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">} . ($IC{$n} // '') . '</svg>';
}

# логотип: метка на карте с колесом внутри — «привезём байк туда, где вы»
my $LOGO_WHEEL = '<circle cx="20" cy="19" r="10.4" fill="none" stroke="#fff" stroke-width="2.6"/><circle cx="20" cy="19" r="2.5" fill="#fff"/><path d="M20 15.6V10M20 22.4V28M22.94 17.3l4.85-2.8M17.06 20.7l-4.85 2.8M17.06 17.3l-4.85-2.8M22.94 20.7l4.85 2.8" stroke="#fff" stroke-width="1.8" stroke-linecap="round"/>';
my $LOGO_PIN = '<path fill="#FF6B2C" d="M20 47.5S3 30.6 3 19a17 17 0 0 1 34 0c0 11.6-17 28.5-17 28.5Z"/>';
sub logo_mark { qq{<svg viewBox="0 0 40 48" aria-hidden="true">$LOGO_PIN$LOGO_WHEEL</svg>} }

# ------------------------------------------------------------ schema.org
sub org_ld {
  return +{
    '@type' => ['AutoRental', 'LocalBusiness'], '@id' => abs_url('/#org'),
    name => $SITE{name}, alternateName => $SITE{legal_name}, url => abs_url('/'),
    logo => abs_url('/assets/img/logo.svg'), image => abs_url('/assets/img/bikes/placeholder.png'),
    description => 'Аренда скутеров, мотоциклов и электроскутеров в Нячанге без залога паспорта. Бесплатная доставка по вашему адресу с первого дня аренды.',
    telephone => $SITE{phone_raw}, email => $SITE{email}, priceRange => '100000–1300000 VND',
    currenciesAccepted => 'VND, RUB, USD, USDT', paymentAccepted => 'Cash, Bank transfer, Cryptocurrency',
    address => { '@type'=>'PostalAddress', streetAddress=>$SITE{street}, addressLocality=>'Nha Trang', addressRegion=>'Khánh Hòa', addressCountry=>'VN' },
    geo => { '@type'=>'GeoCoordinates', latitude=>$SITE{lat}+0, longitude=>$SITE{lng}+0 },
    areaServed => [ map { +{ '@type'=>'Place', name=>$_ } } 'Нячанг', 'Камрань', 'Кханьхоа' ],
    sameAs => [ "https://t.me/$SITE{telegram}", $SITE{vk} ],
    knowsLanguage => ['ru', 'en', 'vi'],
  }
}
sub crumbs_ld {
  my @c = @_; my $i = 0;
  return +{ '@type'=>'BreadcrumbList', itemListElement=>[ map { +{ '@type'=>'ListItem', position=>++$i, name=>$_->[0], item=>abs_url($_->[1]) } } @c ] }
}
sub faq_ld {
  my @f = @_;
  return +{ '@type'=>'FAQPage', mainEntity=>[ map { +{ '@type'=>'Question', name=>$_->[0], acceptedAnswer=>{ '@type'=>'Answer', text=>strip(fill($_->[1])) } } } @f ] }
}
sub product_ld {
  my $b = shift;
  return +{
    '@type'=>'Product', '@id'=>abs_url("/arenda/$b->{slug}/#product"),
    name=>"Аренда $b->{name} в Нячанге", sku=>$b->{slug}, brand=>{ '@type'=>'Brand', name=>$b->{brand} },
    image=>img_abs($b), description=>$b->{short}, category=>$b->{type},
    offers=>{
      '@type'=>'AggregateOffer', priceCurrency=>'VND', lowPrice=>int($b->{pm}/30), highPrice=>$b->{p1}, offerCount=>3,
      availability=>'https://schema.org/InStock', url=>abs_url("/arenda/$b->{slug}/"),
      seller=>{ '@id'=>abs_url('/#org') },
    },
    additionalProperty=>[
      { '@type'=>'PropertyValue', name=>'Объём двигателя', value=>cc_label($b) },
      { '@type'=>'PropertyValue', name=>'Права', value=>lic_label($b->{license}) },
      { '@type'=>'PropertyValue', name=>'Год', value=>$b->{year} },
    ],
  }
}

# ------------------------------------------------------------ layout
sub nav_items {
  ( ['Без прав', '/arenda-bajka-bez-prav/'], ['Как арендовать', '/kak-arendovat/'],
    ['Доставка', '/dostavka/'], ['Права', '/prava-vo-vetname/'], ['О сервисе', '/o-nas/'], ['FAQ', '/faq/'] )
}

my $CAT_MENU;   # одинаковое на всех страницах — собираем один раз
sub header_html {
  my $path = shift;
  my $nav = join '', map { my $cur = $path eq $_->[1] ? ' aria-current="page"' : ''; qq{<a href="${\ u($_->[1])}"$cur>$_->[0]</a>} } nav_items();
  my $tg = "https://t.me/$SITE{telegram}"; my $wa = "https://wa.me/$SITE{whatsapp}";
  $CAT_MENU //= cat_menu();
  my $all = qq{<a class="hcat__all" href="${\ u('/katalog/')}">Весь каталог — ${\ models(scalar @BIKES)} ${\ icon('arrow')}</a>};
  return <<"H";
<header class="header" data-header>
  <div class="container header__in">
    <a class="logo" href="${\ u('/')}" aria-label="MYBIKE — на главную"><span class="logo__mark">${\ logo_mark()}</span><span class="logo__text"><b>MY</b>BIKE</span></a>
    <div class="hcat" data-hcat>
      <button class="hcat__btn" type="button" aria-expanded="false" aria-controls="hcat-menu" data-hcat-btn>${\ icon('menu')}<span>Каталог</span></button>
      <div class="hcat__menu" id="hcat-menu"><div class="hcat__box">$CAT_MENU$all</div></div>
    </div>
    <nav class="nav" aria-label="Основное меню" data-nav>
      <details class="nav__cat"><summary>Каталог ${\ icon('chev')}</summary>$CAT_MENU$all</details>
      $nav
      <div class="nav__mobile-cta"><a class="btn btn--tg" href="$tg" rel="nofollow">${\ icon('telegram')} Написать в Telegram</a><a class="btn btn--light" href="tel:$SITE{phone_raw}">${\ icon('phone')} $SITE{phone}</a></div>
    </nav>
    <div class="header__social">
      <a class="round round--tg" href="$tg" rel="nofollow" aria-label="Telegram" data-goal="tg">${\ icon('telegram')}</a>
      <a class="round round--wa" href="$wa" rel="nofollow" aria-label="WhatsApp" data-goal="wa">${\ icon('whatsapp')}</a>
      <button class="burger" type="button" aria-label="Меню" aria-expanded="false" data-burger>${\ icon('menu')}</button>
    </div>
  </div>
</header>
H
}

sub footer_html {
  my $cats = join '', map { qq{<li><a href="${\ u("/$_->{slug}/")}">$_->{h1}</a></li>} } @CATEGORIES;
  my @pop = sort { $a->{rank} <=> $b->{rank} } @BIKES;
  my $bikes = join '', map { qq{<li><a href="${\ u("/arenda/$_->{slug}/")}">Аренда $_->{name}</a></li>} } @pop;
  my $info = join '', map { qq{<li><a href="${\ u("/$_->{slug}/")}">$_->{nav}</a></li>} } grep { $_->{slug} ne 'politika-konfidencialnosti' } @PAGES;
  my $y = strftime('%Y', localtime);
  return <<"H";
<footer class="footer">
  <div class="container">
    <div class="footer__top">
      <div class="footer__brand">
        <a class="logo logo--light" href="${\ u('/')}"><span class="logo__mark">${\ logo_mark()}</span><span class="logo__text"><b>MY</b>BIKE</span></a>
        <p>Аренда скутеров и мотоциклов в Нячанге без залога паспорта. Бесплатная доставка по вашему адресу с первого дня аренды.</p>
        <div class="footer__contacts">
          <a href="https://t.me/$SITE{telegram}" rel="nofollow">${\ icon('telegram')} Telegram</a>
          <a href="https://wa.me/$SITE{whatsapp}" rel="nofollow">${\ icon('whatsapp')} WhatsApp</a>
          <a href="tel:$SITE{phone_raw}">${\ icon('phone')} $SITE{phone}</a>
          <a href="mailto:$SITE{email}">${\ icon('mail')} $SITE{email}</a>
          <span>${\ icon('pin')} $SITE{address}</span>
          <span>${\ icon('clock')} $SITE{hours}</span>
        </div>
      </div>
      <div><p class="footer__h">Подборки</p><ul>$cats<li><a href="${\ u('/katalog/')}">Весь каталог</a></li></ul></div>
      <div><p class="footer__h">Модели</p><ul class="footer__cols">$bikes</ul></div>
      <div><p class="footer__h">Информация</p><ul>$info<li><a href="${\ u('/faq/')}">Вопросы и ответы</a></li></ul></div>
    </div>
    <div class="footer__bottom"><span>© $y MYBIKE. Аренда байков в Нячанге.</span><a href="${\ u('/politika-konfidencialnosti/')}">Политика конфиденциальности</a></div>
  </div>
</footer>
H
}

# крупное название модели без марки и размер шрифта, при котором строка занимает всю рамку
sub ghost_word {
  my $b = shift;
  (my $word = $b->{name}) =~ s/^\Q$b->{brand}\E\s+//; $word = uc $word;
  my %em; @em{split //, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 '} = (.551,.588,.563,.586,.447,.434,.582,.61,.301,.349,.567,.443,.704,.561,.586,.571,.586,.6,.514,.445,.588,.526,.697,.515,.493,.433,.55,.385,.514,.514,.524,.509,.538,.439,.521,.538,.256);   # ширины букв Oswald 700
  my $em = 0; $em += ($em{$_} // .55) - .02 for split //, $word;
  ($word, sprintf '%.1f', min(95 / $em, 33));
}

sub booking_modal {
  my @sorted = sort { $a->{p1} <=> $b->{p1} } @BIKES;
  my $opts = join '', map {
    my ($word, $fs) = ghost_word($_);
    my $ph = (photos($_))[0] eq 'placeholder.png' ? ' data-ph' : '';
    qq{<option value="$_->{slug}" data-p1="$_->{p1}" data-p7="$_->{p7}" data-pm="$_->{pm}" data-name="${\ esc($_->{name})}" data-img="${\ img_url($_)}" data-word="$word" data-fs="$fs" data-sub="$_->{type}${\ (cc_label($_) =~ m{\d} ? q{ · } . cc_label($_) : q{})} · $_->{year}"$ph>$_->{name} — от ${\ vnd($_->{p7})}/день</option>}
  } @sorted;
  return <<"H";
<div class="modal" id="booking" role="dialog" aria-modal="true" aria-labelledby="booking-title" hidden data-modal>
  <div class="modal__backdrop" data-close></div>
  <form class="modal__box bk" data-booking-form novalidate tabindex="-1">
    <div class="bk__bike" data-bk-bike>
      <span class="bk__word" aria-hidden="true" data-bk-word></span>
      <img class="bk__img" alt="" width="900" height="600" data-bk-img>
      <div class="bk__name"><b data-bk-name></b><span class="bk__sub" data-bk-sub></span><span class="bk__per" data-bk-per></span></div>
      <label class="bk__change"><span>Сменить</span><select name="bike" required aria-label="Сменить байк">$opts</select></label>
    </div>
    <div class="bk__form">
      <div class="bk__hd"><button class="bk__i bk__back" type="button" aria-label="Назад" data-bk-prev>${\ icon('chev')}</button><p class="bk__cap" id="booking-title">Бронирование</p><button class="bk__i" type="button" aria-label="Закрыть" data-close>${\ icon('close')}</button></div>
      <ol class="bk__prog"><li>Даты</li><li>Адрес</li><li>Контакт</li></ol>
      <div class="bk__panes">
      <div class="bk__pane" data-bk-pane="1">
        <div class="bk__h"><p tabindex="-1">Выберите даты</p><button class="bk__i bk__back" type="button" aria-label="Раньше" data-bk-page="-1">${\ icon('chev')}</button><button class="bk__i bk__fwd" type="button" aria-label="Позже" data-bk-page="1">${\ icon('chev')}</button></div>
        <div class="bk__wd" aria-hidden="true"><i>пн</i><i>вт</i><i>ср</i><i>чт</i><i>пт</i><i>сб</i><i>вс</i></div>
        <div class="bk__cal" role="group" aria-label="Даты получения и возврата" data-bk-cal></div>
        <input type="hidden" name="from">
      </div>
      <div class="bk__pane" data-bk-pane="2" hidden>
        <div class="bk__h"><p tabindex="-1" data-bk-where>Куда привезти байк</p></div>
        <textarea class="bk__in bk__in--big" name="place" placeholder="Адрес или название места" aria-label="Адрес или название места" maxlength="280" autocomplete="street-address" enterkeyhint="done" data-pickup="${\ esc($SITE{address} =~ s/^Вьетнам, //r)}"></textarea>
        <label class="bk__self"><input type="checkbox" name="self"><i>${\ icon('check')}</i><span>Заберу сам</span></label>
      </div>
      <div class="bk__pane" data-bk-pane="3" hidden>
        <div class="bk__h"><p tabindex="-1" id="bk-ask">Куда вам ответить</p></div>
        <div class="bk__via" role="radiogroup" aria-labelledby="bk-ask">
          <label class="bk__m bk__m--tg"><input type="radio" name="via" value="tg" checked><span>${\ icon('telegram')}Telegram</span></label>
          <label class="bk__m bk__m--wa"><input type="radio" name="via" value="wa"><span>${\ icon('whatsapp')}WhatsApp</span></label>
        </div>
        <input class="bk__in" type="tel" name="contact" maxlength="60" autocomplete="tel" enterkeyhint="done" required>
        <label class="bk__self bk__agree"><input type="checkbox" name="agree" required><i>${\ icon('check')}</i><span>Даю <a href="${\ u('/politika-konfidencialnosti/')}#soglasie" target="_blank" rel="noopener">согласие на обработку персональных данных</a> по <a href="${\ u('/politika-konfidencialnosti/')}" target="_blank" rel="noopener">политике конфиденциальности</a></span></label>
      </div>
      </div>
      <div class="bk__total" aria-live="polite"><span><span data-bk-label></span><small data-bk-range></small></span><b data-bk-sum></b></div>
      <button class="btn btn--orange bk__go" type="submit">Дальше</button>
      <div class="bk__done" data-bk-done role="status" hidden>
        <i class="bk__ok">${\ icon('check')}</i>
        <b data-bk-dtitle></b><p data-bk-dtext></p>
        <div class="bk__sum" data-bk-dsum></div>
        <a class="btn" target="_blank" rel="noopener" data-bk-chat></a>
        <button class="bk__later" type="button" data-close>Закрыть</button>
      </div>
    </div>
  </form>
</div>
<div class="toast" data-toast hidden></div>
H
}

sub breadcrumbs_html {
  my @c = @_;
  my @parts;
  for my $i (0..$#c) {
    push @parts, $i == $#c ? qq{<span aria-current="page">$c[$i][0]</span>} : qq{<a href="${\ u($c[$i][1])}">$c[$i][0]</a>};
  }
  '<nav class="crumbs container" aria-label="Хлебные крошки">' . join('<span class="crumbs__sep">/</span>', @parts) . '</nav>';
}

sub verification_meta {
  join "\n", grep { $_ }
    ($SITE{yandex_verification} ? qq{<meta name="yandex-verification" content="${\ esc($SITE{yandex_verification})}">} : ''),
    ($SITE{google_verification} ? qq{<meta name="google-site-verification" content="${\ esc($SITE{google_verification})}">} : '');
}
sub counters_html {
  my $h = '';
  if (($SITE{ym} // '') =~ /^(\d+)$/) {
    $h .= qq{<script>(function(m,e,t,r,i,k,a){m[i]=m[i]||function(){(m[i].a=m[i].a||[]).push(arguments)};m[i].l=1*new Date();k=e.createElement(t),a=e.getElementsByTagName(t)[0],k.async=1,k.src=r,a.parentNode.insertBefore(k,a)})(window,document,"script","https://mc.yandex.ru/metrika/tag.js","ym");ym($1,"init",{clickmap:true,trackLinks:true,accurateTrackBounce:true,webvisor:true});</script><noscript><div><img src="https://mc.yandex.ru/watch/$1" style="position:absolute;left:-9999px" alt=""></div></noscript>\n};
  }
  if (($SITE{ga} // '') =~ /^(G-[A-Z0-9]+)$/) {
    $h .= qq{<script async src="https://www.googletagmanager.com/gtag/js?id=$1"></script><script>window.dataLayer=window.dataLayer||[];function gtag(){dataLayer.push(arguments)}gtag("js",new Date());gtag("config","$1");</script>\n};
  }
  $h;
}
sub site_js_config {
  my %c = (tg=>$SITE{telegram}, wa=>$SITE{whatsapp}, rub=>$SITE{rub_rate} + 0, base=>$B);
  $c{ym} = $SITE{ym} + 0 if ($SITE{ym} // '') =~ /^\d+$/;
  $c{sb} = { url=>$SITE{sb_url}, key=>$SITE{sb_key} } if $SITE{sb_url} && $SITE{sb_key};
  (my $j = $JSON->encode(\%c)) =~ s{</}{<\\/}g;
  $j;
}

sub page {
  my %a = @_;
  my $path = $a{path};
  my $canon = abs_url($path);
  my @ld = ( org_ld(), { '@type'=>'WebSite', '@id'=>abs_url('/#site'), url=>abs_url('/'), name=>$SITE{name}, inLanguage=>'ru', publisher=>{ '@id'=>abs_url('/#org') } } );
  push @ld, @{ $a{ld} || [] };
  push @ld, crumbs_ld(@{ $a{crumbs} }) if $a{crumbs};
  my $ld = $JSON->encode({ '@context'=>'https://schema.org', '@graph'=>\@ld });
  $ld =~ s{</}{<\\/}g;
  my $robots = ($a{noindex} || $PREVIEW) ? 'noindex, follow' : 'index, follow, max-image-preview:large, max-snippet:-1';
  my $og = abs_url('/assets/img/og.png');
  my $title = esc($a{title}); my $desc = esc($a{desc});
  my $bodyclass = $a{bodyclass} // q{};
  my $crumbs = $a{crumbs} ? breadcrumbs_html(@{ $a{crumbs} }) : '';
  push @SITEMAP, [$path, $a{priority} // '0.7'] unless $a{noindex} || $a{nositemap};
  my $html = <<"H";
<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$title</title>
<meta name="description" content="$desc">
<meta name="robots" content="$robots">
<link rel="canonical" href="$canon">
<link rel="alternate" hreflang="ru" href="$canon">
<link rel="alternate" hreflang="x-default" href="$canon">
<meta name="geo.region" content="VN-34">
<meta name="geo.placename" content="Nha Trang">
<meta name="geo.position" content="$SITE{lat};$SITE{lng}">
<meta name="ICBM" content="$SITE{lat}, $SITE{lng}">
<meta property="og:type" content="website">
<meta property="og:locale" content="ru_RU">
<meta property="og:site_name" content="MYBIKE">
<meta property="og:title" content="$title">
<meta property="og:description" content="$desc">
<meta property="og:url" content="$canon">
<meta property="og:image" content="$og">
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#FF6B2C">
${\ verification_meta()}
<link rel="icon" href="${\ u('/assets/img/favicon.svg')}" type="image/svg+xml">
<link rel="manifest" href="${\ u('/manifest.webmanifest')}">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Oswald:wght\@500;600;700&family=Manrope:wght\@400;500;600;700;800&display=swap">
<link rel="stylesheet" href="${\ u('/assets/css/style.css')}?v=$VER">
<script type="application/ld+json">$ld</script>
${\ counters_html()}
</head>
<body class="$bodyclass">
<a class="skip" href="#main">Перейти к содержимому</a>
${\ header_html($path)}
<main id="main">
$crumbs
$a{body}
</main>
${\ footer_html()}
${\ booking_modal()}
<script>window.MYBIKE=${\ site_js_config()};</script>
<script src="${\ u('/assets/js/app.js')}?v=$VER" defer></script>
</body>
</html>
H
  write_file($path, $html);
}

# ------------------------------------------------------------ components
# три цены по сроку: активная ступень подсвечена, по клику ставит её срок; скидка — к цене 1–6 дней
sub price_tiers {
  my ($b, $d) = @_;
  my $cur = $d >= 30 ? 30 : $d >= 7 ? 7 : 1;
  join '', map {
    my ($from, $label) = @$_;
    my $p = rate($b, $from); my $off = int((1 - $p / $b->{p1}) * 100 + 0.5);
    qq{<button type="button" class="ptier${\ ($from == $cur ? ' is-on' : '')}" data-set-days="$from"><span>$label</span><b>${\ vnd(r100($p))}</b>${\ ($off > 0 ? "<i>−$off%</i>" : '')}</button>}
  } [1, '1–6 дней'], [7, 'от 7 дней'], [30, 'от 30 дней'];
}

# «Срок аренды  − N дней +»: число можно ввести вручную; одинаково в карточке и на странице байка
sub term_row {
  my $days = shift;
  my ($dword) = plural($days, 'день', 'дня', 'дней') =~ /\x{a0}(.+)/;
  qq{<div class="bike__term"><span>Срок аренды</span><div class="stepper"><button type="button" data-step="-1" aria-label="Меньше дней">−</button><label class="stepper__val"><input type="number" inputmode="numeric" min="1" max="$MAX_DAYS" value="$days" style="width:${\ length($days)}ch" data-days-input aria-label="Срок аренды, дней"><span data-days-word>$dword</span></label><button type="button" data-step="1" aria-label="Больше дней">+</button></div></div>};
}

sub bike_card {
  my ($b, %o) = @_;
  $o{sfx} //= q{};
  my $url = u("/arenda/$b->{slug}/");
  my $days = $CARD_DAYS;
  my $tot = cost($b, $days);
  my $lic = $b->{license};
  my $licbadge = $lic eq 'none' ? '<span class="badge badge--green">Без прав</span>' : '';
  my $hit = ($b->{popular} && $b->{rank} <= 2) ? '<span class="badge badge--orange">Хит</span>' : '';
  # три главные характеристики: ABS (или коробка), для двоих, права
  (my $gear = $b->{gearbox} // '') =~ s/[\s,(].*//;
  my @feats = (
    $b->{abs} ? ['ABS'] : $gear ? [$gear] : (),
    ($b->{seats} // 0) >= 2 ? ['Для двоих'] : (),
    [$lic eq 'none' ? 'Без прав' : "Права $lic", "lic--$lic"],
  );
  my $feats = join '', map { qq{<li${\ ($_->[1] ? qq{ class="$_->[1]"} : '')}>$_->[0]</li>} } @feats;
  my $h = $o{h} // 'h3';
  my $alt = esc("$b->{name} — аренда в Нячанге");
  my $dw = plural($days, 'день', 'дня', 'дней');
  return <<"H";
<article class="bike" data-bike data-group="$b->{group}" data-license="$lic" data-p1="$b->{p1}" data-p7="$b->{p7}" data-pm="$b->{pm}" data-cc="$b->{cc}" data-rank="$b->{rank}" data-name="${\ esc($b->{name})}" data-slug="$b->{slug}" data-days="$days">
  <a class="bike__img" href="$url" tabindex="-1" aria-hidden="true"><img src="${\ img_url($b)}" alt="$alt" width="540" height="423" loading="lazy" decoding="async"><span class="bike__badges">$licbadge$hit</span></a>
  <div class="bike__body">
    <$h class="bike__name"><a href="$url">$b->{name}</a></$h>
    <p class="bike__meta">$b->{type} · ${\ cc_label($b)} · $b->{year}</p>
    <ul class="bike__feats">$feats</ul>
    ${\ term_row($days)}
    <div class="ptiers" role="group" aria-label="Цена за день по сроку">${\ price_tiers($b, $days)}</div>
    <div class="bike__sum"><span><span data-sum-label>Итого за $dw</span><small><span data-perday>${\ vnd(r100(rate($b, $days)))}</span> в день</small></span><b data-total>${\ vnd($tot)}</b></div>
    <div class="bike__btns"><a class="btn bike__more" href="$url" aria-label="Подробнее: ${\ esc($b->{name})}">Подробнее</a><button class="btn btn--orange bike__book" type="button" data-book="$b->{slug}" data-goal="book_open">Забронировать</button></div>
  </div>
</article>
H
}

sub catalog_block {
  my (%o) = @_;
  $o{sfx} //= q{};
  my @bikes = @{ $o{bikes} };
  my $cards = join '', map { bike_card($_, h=>$o{h}, sfx=>$o{sfx} // '') } @bikes;
  my $full = $o{full};
  my $controls = '';
  # телефон: параметры спрятаны под кнопкой «Фильтр» и раскрываются списком строк прямо на странице; на компьютере это та же колонка слева
  my $fopen = <<"H";
<div class="fbar"><button class="fbar__btn" type="button" aria-expanded="false" aria-controls="filters$o{sfx}" data-filters-open>${\ icon('sliders')}${\ icon('close')} Фильтр <i data-filters-count hidden></i></button><span class="fbar__n" data-shown aria-live="polite">${\ models(scalar @bikes)}</span></div>
<div class="filters" id="filters$o{sfx}" data-filters>
H
  my $group = sub { my ($id, $label, $body) = @_;
    qq{<div class="fgroup"><button class="fgroup__h" type="button" aria-expanded="false" data-fgroup>$label <b data-fval="$id"></b>${\ icon('chev')}</button><div class="fgroup__b">\n<p class="flabel">$label</p>\n$body\n  </div></div>} };
  my $fclose = '<div class="fsort">' . $group->('sort', 'Сортировка', '<button type="button" data-sort-btn="rank">Популярные</button><button type="button" data-sort-btn="cheap">Сначала дешевле</button><button type="button" data-sort-btn="exp">Сначала дороже</button><button type="button" data-sort-btn="cc">По мощности</button>')
    . '</div><button type="button" class="filters__reset" data-reset-all hidden>Сбросить всё</button>';
  chomp $fopen;
  if ($full) {
    my %cnt; $cnt{$_->{group}}++ for @bikes;
    my $chips = qq{<button type="button" class="chip is-active" data-group-btn="all">Все <i>${\ scalar @bikes}</i></button>}
      . join '', map { qq{<button type="button" class="chip" data-group-btn="$_">$GROUP{$_}[0] <i>$cnt{$_}</i></button>} } grep { $cnt{$_} } @GROUP_ORDER;
    $controls = <<"H";
$fopen
  <div class="filters__row">
    <div class="fgroup"><button class="fgroup__h" type="button" aria-expanded="false" data-fgroup>Права категории A <b data-fval="lic"></b>${\ icon('chev')}</button><div class="fgroup__b">
    <p class="flabel">Права категории A</p>
    <div class="seg" role="group" aria-label="Права категории A">
      <button type="button" class="seg__btn is-active" data-lic-btn="all">Не важно</button>
      <button type="button" class="seg__btn" data-lic-btn="none">Нет прав</button>
      <button type="button" class="seg__btn" data-lic-btn="yes">Есть права</button>
    </div>
    </div></div>
    <label class="sort">Сортировка
      <select data-sort><option value="rank">Популярные</option><option value="cheap">Сначала дешевле</option><option value="exp">Сначала дороже</option><option value="cc">По мощности</option></select>
    </label>
  </div>
  ${\ $group->('group', 'Класс байка', qq(<div class="chips" role="group" aria-label="Класс байка">$chips</div>))}
  <div class="fgroup"><button class="fgroup__h" type="button" aria-expanded="false" data-fgroup>Срок аренды <b data-fval="days"></b>${\ icon('chev')}</button><div class="fgroup__b">
  <div class="filters__days">
    <label for="days-all$o{sfx}">Срок аренды <output data-days-all>${\ plural($CARD_DAYS, 'день', 'дня', 'дней')}</output></label>
    <input id="days-all$o{sfx}" type="range" min="1" max="60" value="$CARD_DAYS" aria-label="Срок аренды в днях" data-range-all>
  </div>

  </div></div>
$fclose
</div>
H
  } else {
    $controls = <<"H";
$fopen
  <div class="filters__row"><label class="sort">Сортировка
    <select data-sort><option value="rank">Популярные</option><option value="cheap">Сначала дешевле</option><option value="exp">Сначала дороже</option><option value="cc">По мощности</option></select>
  </label></div>
  ${\ $group->('group', 'Подборка', qq(<nav class="chips" aria-label="Подборки">$o{links}</nav>))}
  <div class="fgroup"><button class="fgroup__h" type="button" aria-expanded="false" data-fgroup>Срок аренды <b data-fval="days"></b>${\ icon('chev')}</button><div class="fgroup__b">
  <div class="filters__days">
    <label for="days-all$o{sfx}">Срок аренды <output data-days-all>${\ plural($CARD_DAYS, 'день', 'дня', 'дней')}</output></label>
    <input id="days-all$o{sfx}" type="range" min="1" max="60" value="$CARD_DAYS" aria-label="Срок аренды в днях" data-range-all>
  </div>

  </div></div>
$fclose
</div>
H
  }
  return <<"H";
<div class="catalog" data-catalog>
$controls
<div class="grid" data-grid>$cards</div>
<div class="empty" data-empty hidden><p>Под эти условия байков нет. Без прав категории A доступны только <a href="${\ u('/arenda-bajka-bez-prav/')}">мопеды 50 см³ и электроскутеры</a>.</p><button class="btn btn--dark" type="button" data-reset>Сбросить фильтры</button></div>
</div>
H
}

sub plural { my ($n, @f) = @_; my $m = $n % 100; my $d = $n % 10; "$n\x{a0}" . $f[ $m >= 11 && $m <= 14 ? 2 : $d == 1 ? 0 : $d >= 2 && $d <= 4 ? 1 : 2 ] }
sub models { plural(shift, 'модель', 'модели', 'моделей') }

# список для плиток и меню «Каталог»: «Все байки» + непустые подборки → { url, title, sub, bikes, top }
sub cat_list {
  my $all_url = shift // u('/katalog/');
  my @l = ({ url=>$all_url, title=>'Все байки', sub=>'Весь парк', bikes=>[@BIKES] },
    map { my @m = filter_bikes($_->{filter}); @m ? { url=>u("/$_->{slug}/"), title=>$_->{chip}, sub=>$_->{short}, bikes=>\@m } : () } @CATEGORIES);
  $_->{top} = (sort { $a->{rank} <=> $b->{rank} || $a->{p1} <=> $b->{p1} } @{ $_->{bikes} })[0] for @l;
  @l;
}

# плитка категории: счётчик, фото самого популярного байка, название; при наведении — фирменный цвет
sub cat_tile {
  my $c = shift; my @m = @{ $c->{bikes} };
  return qq{<a class="tile" href="$c->{url}"><span class="tile__n">${\ models(scalar @m)}</span><span class="tile__img"><img src="${\ img_url($c->{top})}" alt="${\ esc($c->{top}{name})}" width="540" height="423" loading="lazy" decoding="async"></span><span class="tile__t">$c->{title}</span><span class="tile__s">$c->{sub}</span><span class="tile__p">от\x{a0}${\ vnd(min_p(@m))} в день</span></a>};
}

sub cat_tiles {
  my $cur = shift // '';
  # на странице каталога «Все байки» ведёт к списку моделей ниже
  qq{<div class="tiles">${\ join '', map { cat_tile($_) } cat_list($cur eq 'katalog' ? '#models' : undef)}</div>};
}

# главная, «Выберите свой идеальный байк»: бенто — большая карточка «Без прав», шесть подборок и «Весь каталог»
sub cat_bento {
  my @BENTO = (['arenda-bajka-bez-prav', 'candy50'], ['arenda-elektroskutera', 'evo200'], ['skutery-110-125cc', 'vision110'],
  ['bajki-150-160cc', 'pcx160'], ['bajki-s-abs', 'nvx155'], ['maksi-skutery-300cc', 'xmax300'], ['arenda-motocikla', 'cb500x']);
  my ($all, @cats) = cat_list();
  my %by = map { $_->{url} => $_ } @cats;
  my $arr = qq{<span class="cb__arr" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M7 17 17 7M8 7h9v9"/></svg></span>};
  my $cards = join '', map {
    my ($slug, $pic) = @$_; my $c = $by{ u("/$slug/") };
    $c ? do { my @m = @{ $c->{bikes} };
      qq{<a class="cb" href="$c->{url}"><span class="cb__top"><span class="cb__t">$c->{title}</span>$arr</span><span class="cb__s">$c->{sub}</span><span class="cb__meta"><span class="cb__p">от\x{a0}${\ vnd(min_p(@m))}\x{a0}/ день</span><span>${\ models(scalar @m)}</span></span><img class="cb__img" src="${\ u("/assets/img/cats/$pic.jpg")}" alt="${\ esc("$c->{title} — $c->{top}{name}")}" width="800" height="800" loading="lazy" decoding="async"></a>} } : ''
  } @BENTO;
  my $n = scalar @{ $all->{bikes} };
  $cards .= qq{<a class="cb cb--all" href="$all->{url}"><span class="cb__top"><span class="cb__t">Весь каталог</span>$arr</span><span class="cb__s">Скутеры и мотоциклы на любой бюджет</span><span class="cb__meta"><span class="cb__p">от\x{a0}${\ vnd(min_p(@{ $all->{bikes} }))}\x{a0}/ день</span></span><span class="cb__big">$n <small>${\ (models($n) =~ /\x{a0}(.+)/)[0]}</small></span></a>};
  return qq{<div class="cbento">$cards</div>};
}

# выпадающее меню кнопки «Каталог» в шапке: только подборки — «Все байки» здесь кнопка внизу меню
sub cat_menu {
  my (undef, @cats) = cat_list();
  @cats = grep { $_->{url} ne u('/arenda-skutera/') } @cats;   # «Все скутеры» почти повторяет кнопку «Весь каталог», страница остаётся
  my $items = join '', map {
    my @m = @{ $_->{bikes} };
    qq{<li><a class="hcat__item" href="$_->{url}"><b>$_->{title}</b><small>${\ models(scalar @m)}</small></a></li>}
  } @cats;
  return qq{<ul class="hcat__list">$items</ul>};
}

# «Популярные модели»: горизонтальная лента карточек со стрелками
sub popular_block {
  my @all = @_;
  my @b = grep { $_->{popular} } @all;
  @b = @all[0 .. ($#all < 7 ? $#all : 7)] if @b < 4;
  my $cards = join '', map { bike_card($_, h=>'h3') } @b;
  return (<<"H", @b);
<div class="rail" data-rail>
  <div class="head"><h2 class="h2"><span class="hl">Популярные</span> модели</h2><div class="rail__nav"><button class="rail__btn rail__btn--prev" type="button" data-rail-prev aria-label="Предыдущие модели">${\ icon('arrow')}</button><button class="rail__btn" type="button" data-rail-next aria-label="Следующие модели">${\ icon('arrow')}</button></div></div>
  <div class="rail__track" data-rail-track>$cards</div>
  <div class="rail__more"><a class="btn btn--dark btn--lg" href="${\ u('/katalog/')}">Весь каталог — ${\ models(scalar @all)} ${\ icon('arrow')}</a></div>
</div>
H
}

sub filter_bikes {
  my $f = shift;
  my @b = @BIKES;
  @b = grep { $_->{license} eq $f->{license} } @b if $f->{license};
  if ($f->{groups}) { my %g = map { $_ => 1 } @{ $f->{groups} }; @b = grep { $g{$_->{group}} } @b }
  @b = grep { $_->{p1} <= $f->{maxp1} } @b if $f->{maxp1};
  @b = grep { $_->{abs} } @b if $f->{abs};
  @b = ($f->{sort} // '') eq 'pm' ? sort { $a->{pm} <=> $b->{pm} } @b : sort { $a->{rank} <=> $b->{rank} || $a->{p1} <=> $b->{p1} } @b;
  @b;
}


sub faq_html {
  my @f = @_;
  my $items = join '', map { qq{<details class="faq__item"><summary>${\ esc($_->[0])}<span>${\ icon('chev')}</span></summary><div class="faq__a">${\ fill($_->[1])}</div></details>} } @f;
  qq{<div class="faq">$items</div>};
}

# главная, «Частые вопросы»: слева тёмная карточка с заголовком и кнопками, справа вопросы-карточки в две колонки
sub faq_bento {
  my @f = @_;
  my $items = join '', map { qq{<details class="fqb__it"><summary><b>${\ esc($_->[0])}</b><i class="fqb__pl" aria-hidden="true"></i></summary><div class="fqb__a">${\ fill($_->[1])}</div></details>} } @f;
  return <<"H";
<section class="section"><div class="container fqb">
  <div class="fqb__main"><h2 class="h2">Частые <span class="hl">вопросы</span></h2><p>Права, оплата, доставка и что делать, если в дороге что-то случилось</p>
    <div class="fqb__btns"><a class="btn btn--tg btn--lg" href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg">${\ icon('telegram')} Задать вопрос</a><a class="btn btn--wa btn--lg" href="https://wa.me/$SITE{whatsapp}" rel="nofollow" data-goal="wa">${\ icon('whatsapp')} WhatsApp</a></div>
  </div>
  <div class="fqb__list">$items</div>
</div></section>
H
}

# иллюстрация под текстом карточки преимущества (по ключу иконки): элементы интерфейса или SVG-рисунок
sub inc_art {
  my $k = shift;
  my $ic = sub { my ($n, $pos) = @_; qq{<span class="art-ic art-ic--${\ ($pos // 'r')}">${\ icon($n)}</span>} };
  my $msg = sub { my ($t, $me) = @_; qq{<span class="art-msg${\ ($me ? ' art-msg--me' : '')}">$t</span>} };
  my %art = (
    # паспорт остаётся у клиента: обложка, фото для договора и отметка
    passport => sub { q{<svg class="art-svg" viewBox="0 0 260 170">
<g transform="rotate(-8 105 90)"><rect x="48" y="14" width="114" height="150" rx="12" fill="#2B2B2B"/><rect x="56" y="22" width="98" height="134" rx="8" fill="none" stroke="#FF6B2C" stroke-opacity=".45" stroke-width="1.5"/><circle cx="105" cy="72" r="22" fill="none" stroke="#FF6B2C" stroke-width="3"/><ellipse cx="105" cy="72" rx="10" ry="22" fill="none" stroke="#FF6B2C" stroke-width="2.5"/><path d="M83 72h44" stroke="#FF6B2C" stroke-width="2.5"/><text x="105" y="124" text-anchor="middle" fill="#fff" font-size="12" font-weight="800" letter-spacing="3">ПАСПОРТ</text></g>
<g transform="rotate(6 204 50)"><rect x="160" y="16" width="88" height="66" rx="12" class="art-svg__bg"/><rect x="168" y="24" width="34" height="50" rx="6" fill="#FFF1EA"/><circle cx="185" cy="42" r="7" fill="#FF6B2C"/><path d="M174 66c2-6 6-9 11-9s9 3 11 9z" fill="#FF6B2C"/><rect x="208" y="32" width="32" height="5" rx="2.5" fill="#E6E6E6"/><rect x="208" y="43" width="24" height="5" rx="2.5" fill="#E6E6E6"/><rect x="208" y="54" width="28" height="5" rx="2.5" fill="#E6E6E6"/></g>
<rect x="112" y="120" width="140" height="38" rx="19" class="art-svg__bg"/><circle cx="132" cy="139" r="10" fill="#1F9D55"/><path d="m127 139 3.5 3.5 6.5-7" stroke="#fff" stroke-width="2.2" fill="none" stroke-linecap="round" stroke-linejoin="round"/><text x="149" y="143.5" font-size="12.5" font-weight="800" fill="#1E1E1E">Остаётся у вас</text>
</svg>} },
    # доставка: карта с маршрутом от байка до клиента
    truck    => sub { q{<svg class="art-svg" viewBox="0 0 260 170">
<rect x="4" y="4" width="252" height="162" rx="22" class="art-svg__bg"/><path d="M226 4h8a22 22 0 0 1 22 22v118a22 22 0 0 1-22 22h-18q16-40 6-78t4-84z" fill="#DCEBFA"/>
<g stroke="#EFEFEF" stroke-linecap="round" fill="none"><path d="M12 60h200M12 128h200M78 12v146M188 12v146" stroke-width="12"/><path d="M118 158 214 50" stroke-width="8"/></g>
<path d="M44 128h34V78q0-18 18-18h92V46" fill="none" stroke="#FF6B2C" stroke-width="4" stroke-linecap="round" stroke-dasharray="1 9"/>
<circle cx="44" cy="128" r="18" fill="#FF6B2C"/><svg x="32" y="116" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="5.5" cy="17.5" r="2.5"/><circle cx="18.5" cy="17.5" r="2.5"/><path d="M8 17.5h7.5l2.5-7h-3M14 5h2.5l1.5 5.5M5.5 15l2-4H13"/></svg>
<path d="M188 46s-16-14-16-26a16 16 0 0 1 32 0c0 12-16 26-16 26z" fill="#1E1E1E"/><circle cx="188" cy="20" r="6" fill="#fff"/>
<rect x="92" y="10" width="74" height="24" rx="12" fill="#1E1E1E"/><text x="129" y="26" text-anchor="middle" font-size="11" font-weight="700" fill="#fff">Вы здесь</text>
<rect x="16" y="76" width="50" height="24" rx="12" fill="#FF6B2C"/><text x="41" y="92" text-anchor="middle" font-size="11.5" font-weight="800" fill="#fff">0 ₫</text>
</svg>} },
    # шлемы: взрослые M и L и детский
    helmet   => sub { q{<svg class="art-svg" viewBox="0 0 260 160">
<defs><g id="art-hm"><path d="M8 70C4 34 30 8 62 8c30 0 46 24 46 50v12q0 8-8 8H16q-7 0-8-8z"/><path d="M10 66h98v6q0 6-8 6H16q-6 0-6-6z" fill="#000" fill-opacity=".18"/><path d="M56 34h48q3 0 3.5 6l.5 18q0 4-4 4H58q-10 0-10-14t8-14z" fill="#2A2F36"/><path d="M62 40h34" stroke="#fff" stroke-opacity=".4" stroke-width="3" stroke-linecap="round"/><path d="M16 54Q26 22 60 16" stroke="#fff" stroke-opacity=".45" stroke-width="5" fill="none" stroke-linecap="round"/></g></defs>
<use href="#art-hm" fill="#333" transform="translate(120 10) scale(1.12)"/>
<use href="#art-hm" fill="#FF6B2C" transform="translate(12 42) scale(1.12)"/>
<use href="#art-hm" fill="#FFB792" transform="translate(166 92) scale(.55)"/>
<g font-size="12" font-weight="800" text-anchor="middle"><circle cx="38" cy="56" r="13" class="art-svg__bg"/><text x="38" y="60.5" fill="#1E1E1E">M</text><circle cx="234" cy="18" r="13" class="art-svg__bg"/><text x="234" y="22.5" fill="#1E1E1E">L</text></g>
<rect x="155" y="136" width="90" height="22" rx="11" fill="#1E1E1E"/><text x="200" y="151" text-anchor="middle" font-size="11" font-weight="700" fill="#fff">Детский · 0 ₫</text>
</svg>} },
    # держатель с телефоном на руле и капли дождя
    rain     => sub { q{<svg class="art-svg" viewBox="0 0 260 170">
<g fill="#BFD9F5"><path d="M30 14c5 7 7 11 7 14a7 7 0 0 1-14 0c0-3 2-7 7-14z"/><path d="M62 58c4 6 6 9 6 12a6 6 0 0 1-12 0c0-3 2-6 6-12z"/><path d="M26 96c5 7 7 11 7 14a7 7 0 0 1-14 0c0-3 2-7 7-14z"/><path d="M222 20c4 6 6 9 6 12a6 6 0 0 1-12 0c0-3 2-6 6-12z"/><path d="M200 60c5 7 7 11 7 14a7 7 0 0 1-14 0c0-3 2-7 7-14z"/></g>
<path d="M18 152h224" stroke="#333" stroke-width="10" stroke-linecap="round"/><path d="M14 152h30M216 152h30" stroke="#1E1E1E" stroke-width="15" stroke-linecap="round"/>
<rect x="116" y="134" width="28" height="24" rx="6" fill="#555"/><path d="M101 44h-6v82h6M159 44h6v82h-6" stroke="#555" stroke-width="5" fill="none" stroke-linejoin="round"/>
<rect x="96" y="12" width="68" height="126" rx="13" fill="#1E1E1E"/><rect x="101" y="18" width="58" height="114" rx="9" fill="#FFF1EA"/>
<path d="M101 60h58M101 100h58M126 18v114" stroke="#fff" stroke-width="5"/><path d="M114 120v-20h26V60h10V36" fill="none" stroke="#FF6B2C" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/><circle cx="150" cy="34" r="5" fill="#1E1E1E"/><circle cx="114" cy="120" r="5.5" fill="#FF6B2C" stroke="#fff" stroke-width="2"/>
<rect x="150" y="99" width="108" height="26" rx="13" class="art-svg__bg"/><path d="M164 106c3 4 4 6 4 8a4 4 0 0 1-8 0c0-2 1-4 4-8z" fill="#7FB4EA"/><text x="174" y="116.5" font-size="11.5" font-weight="800" fill="#1E1E1E">2 дождевика</text>
</svg>} },
    wrench   => sub { $msg->('Пробил колесо у Хон Чонг 😩') . $msg->('Не переживайте, уже везём замену 🛵', 1) . $ic->('wrench') },
    chat     => sub { $msg->('Куда съездить в выходные?') . $msg->('Ба Хо или Зоклет — скинули маршрут и заправки 👌', 1) . $ic->('chat') },
    # оплата: купюра в донгах, карты в рублях и долларах, монета USDT
    card     => sub { q{<svg class="art-svg" viewBox="0 0 260 160">
<g transform="rotate(-12 80 70)"><rect x="18" y="34" width="130" height="70" rx="10" fill="#DFF3E7"/><rect x="26" y="42" width="114" height="54" rx="6" fill="none" stroke="#1F9D55" stroke-opacity=".35" stroke-width="1.5"/><circle cx="83" cy="69" r="16" fill="none" stroke="#1F9D55" stroke-opacity=".5" stroke-width="2"/><text x="83" y="75" text-anchor="middle" font-size="17" font-weight="800" fill="#1F9D55">₫</text></g>
<g transform="rotate(8 174 62)"><rect x="104" y="18" width="140" height="88" rx="14" fill="#333"/><rect x="104" y="36" width="140" height="14" fill="#1E1E1E"/><text x="230" y="94" text-anchor="end" font-size="18" font-weight="800" fill="#fff">$</text></g>
<g transform="rotate(-3 128 108)"><rect x="54" y="62" width="150" height="92" rx="14" fill="#FF6B2C"/><rect x="70" y="82" width="28" height="21" rx="4" fill="#FFD9B8"/><path d="M70 92.5h28M84 82v21" stroke="#E2551A" stroke-width="1"/><text x="70" y="140" font-size="13" font-weight="700" fill="#fff" letter-spacing="1.5">•••• 2468</text><text x="190" y="106" text-anchor="end" font-size="28" font-weight="800" fill="#fff">₽</text></g>
<circle cx="216" cy="128" r="24" fill="#26A17B"/><circle cx="216" cy="128" r="19" fill="none" stroke="#fff" stroke-opacity=".35" stroke-width="2"/><text x="216" y="131.5" text-anchor="middle" font-size="10.5" font-weight="800" fill="#fff">USDT</text>
</svg>} },
    coin     => sub {
      my ($b) = sort { $a->{rank} <=> $b->{rank} || $a->{p1} <=> $b->{p1} } @BIKES;
      my $off = int((1 - $b->{p7} / $b->{p1}) * 100 + 0.5);
      qq{<span class="art-card art-r1"><b class="art-card__h">$b->{name}</b><span class="art-tier"><span>1–6 дней</span><b>${\ vnd($b->{p1})}</b></span><span class="art-tier art-tier--hl"><span>7–29 дней <i>−$off%</i></span><b>${\ vnd($b->{p7})}</b></span><span class="art-tier"><span>30 дней</span><b>${\ vnd($b->{pm} / 30)}</b></span></span>} . $ic->('coin')
    },
  );
  return $art{$k} ? $art{$k}->() : $ic->($k, 'c');
}

# «Что входит в аренду»: лента карточек со стрелками — один ряд, чтобы блок помещался в экран
sub included_html {
  my ($title, $p) = @_;
  my $items = join '', map { (my $t = $_->[2]) =~ s/\.\s*$//; qq{<li class="inc"><b class="inc__t">$_->[1]</b><p>$t</p><div class="inc__art inc__art--$_->[0]" aria-hidden="true">${\ inc_art($_->[0])}</div></li>} } @INCLUDED;
  my $nav = qq{<div class="rail__nav"><button class="rail__btn rail__btn--prev" type="button" data-rail-prev aria-label="Назад">${\ icon('arrow')}</button><button class="rail__btn" type="button" data-rail-next aria-label="Вперёд">${\ icon('arrow')}</button></div>};
  my $side = $p ? qq{<div class="head__side"><p class="head__p">$p</p>$nav</div>} : $nav;
  qq{<div class="rail" data-rail><div class="head head--rail"><h2 class="h2">$title</h2>$side</div><ul class="incs" data-rail-track>$items</ul></div>};
}

sub compare_html {
  my $rows = join '', map { qq{<tr><td>$_->[0]</td><td class="yes">${\ icon('check')} $_->[1]</td><td class="no">$_->[2]</td></tr>} } @COMPARE;
  qq{<div class="table-wrap"><table class="table table--cmp"><thead><tr><th></th><th>MYBIKE</th><th>Обычный прокат</th></tr></thead><tbody>$rows</tbody></table></div>};
}

sub steps_html {
  my $i = 0;
  my @ic = qw(scooter calendar check key);   # иконка в кружке справа сверху, по шагу
  my $items = join '', map { $i++; my $cls = $i == @STEPS ? ' step--orange' : ''; qq{<li class="step$cls"><span class="step__ic">${\ icon($ic[$i - 1] // 'check')}</span><b>$_->[0]</b><p>$_->[1]</p></li>} } @STEPS;
  qq{<ol class="steps">$items</ol>};
}

sub cta_block {
  my ($title, $text, $bike) = @_;   # $bike — байк страницы: тогда переписка в телефоне про него
  $title //= q{Не знаете, <span class="hl hl--w">какой байк</span> выбрать?};
  $text  //= 'Напишите нам — подберём байк под ваши права, маршруты и бюджет и привезём его по вашему адресу';
  my $nb = "\x{a0}";
  my $cb = $bike // (grep { $_->{slug} eq 'kymco-candy-50' } @BIKES)[0];
  my $p7 = vnd($cb->{p7});
  my $img = img_url($cb);
  (my $nm = $cb->{name}) =~ s/ (?=\S+$)/$nb/;
  my ($ask, $ans) = $bike
    ? ("Свободен $cb->{name} на неделю?", 'Да, свободен. Доставка и 2 шлема входят в цену')
    : ('Привет! Нужен байк на неделю, прав нет', "Подойдёт $nm: права не нужны, удобно вдвоём");
  # справа телефон, свёрстанный в HTML: переписка с MYBIKE и плавающие карточки
  return <<"H";
<section class="section"><div class="container"><div class="cta">
  <div class="cta__text"><h2 class="cta__t">$title</h2><p>$text</p>
    <div class="cta__btns"><a class="btn btn--tg btn--lg" href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg">${\ icon('telegram')} Написать в Telegram</a><a class="btn btn--wa btn--lg" href="https://wa.me/$SITE{whatsapp}" rel="nofollow" data-goal="wa">${\ icon('whatsapp')} WhatsApp</a></div>
  </div>
  <div class="cta__art" aria-hidden="true">
    <div class="phone"><div class="phone__scr">
      <div class="phone__top"><span>10:24</span><i></i></div>
      <div class="phone__hd"><span class="phone__ava">${\ logo_mark()}</span><div><b>MYBIKE</b><small>онлайн</small></div></div>
      <div class="phone__chat">
        <p class="pm pm--me">$ask</p>
        <p class="pm">$ans</p>
        <div class="pm pm--card"><img src="$img" alt="$cb->{name}" width="900" height="600" loading="lazy" decoding="async"><b>$cb->{name}</b><span>$p7 / день от 7 дней</span></div>
        <p class="pm">Привезём завтра к 10:00?</p>
        <p class="pm pm--me">Да, давайте 👍</p>
      </div>
    </div></div>
    <div class="cta__chip cta__chip--a"><span>${\ icon('card')}</span><div><small>Оплата</small><b>Рублями или донгами</b></div></div>
    <div class="cta__chip cta__chip--b"><span>${\ icon('truck')}</span><div><small>Доставка</small><b>По вашему адресу</b></div></div>
  </div>
</div></div></section>
H
}

sub delivery_table {
  my $rows = join '', map { qq{<tr><td>$_->[0]</td><td><b>$_->[1]</b></td><td>$_->[2]</td></tr>} } @DELIVERY;
  qq{<div class="table-wrap"><table class="table"><thead><tr><th>Куда</th><th>Стоимость</th><th>Время</th></tr></thead><tbody>$rows</tbody></table></div>};
}

# главная, «О нас»: слева рассказ о сервисе, справа коллаж «маршрут»: клиент → выбор байка → поездка
sub about_html {
  my $tg = "https://t.me/$SITE{telegram}";
  my $img = sub { u("/assets/img/$_[0]") };
  my $route = '<svg class="art__route" viewBox="0 0 100 100" preserveAspectRatio="none"><path class="r-d" d="M91 8C86 18 99 26 92 33S99 46 92 53 99 66 92 73 97 88 90 95S60 98 40 98 16 97 12 94" fill="none" stroke="#FF6B2C" stroke-width="3" stroke-dasharray="1 9" stroke-linecap="round" vector-effect="non-scaling-stroke"/><path class="r-m" d="M93 6C99 11 99 17 97 23L97 82C97 92 90 95 80 94S66 99 56 97 44 92 34 95 22 99 13 95" fill="none" stroke="#FF6B2C" stroke-width="3" stroke-dasharray="1 9" stroke-linecap="round" vector-effect="non-scaling-stroke"/></svg>';
  return qq{<section class="section section--grey about-sec"><div class="container about">
  <div class="about__text">
    <h2 class="h2">Аренда байка <span class="hl">без лишних хлопот</span></h2>
    <p>MYBIKE — новый прокат скутеров и мотоциклов в Нячанге. Мы открылись, чтобы взять байк было так же просто, как вызвать такси: выбрали модель на сайте, договорились о времени, и байк уже у вас</p>
    <p>Собираем парк из свежих моделей и готовим каждый байк перед выдачей сами: проверяем тормоза, свет и шины, моем и заправляем. Сейчас в парке ${\ models(scalar @BIKES)}, от мопедов без прав до мотоциклов</p>
    <div class="about__btns"><a class="btn btn--orange btn--lg" href="#catalog">Выбрать байк</a><a class="btn btn--tg btn--lg" href="$tg" rel="nofollow" data-goal="tg">${\ icon('telegram')} Написать нам</a></div>
  </div>
  <div class="about__art" aria-hidden="true">
    $route
    <span class="art__pin art__pin--a">${\ icon('pin')} Вы здесь</span>
    <figure class="art__pol art__pol--a"><img src="${\ $img->('about.jpg')}" alt="Парк байков MYBIKE в Нячанге" width="1400" height="933" decoding="async"><figcaption>выбираете байк</figcaption></figure>
    <div class="art__msg"><i>M</i><div><b>MYBIKE</b><span>Можем привезти байк прямо к вам, а можете забрать его самостоятельно</span></div><time>10:24</time></div>
    <img class="art__main" src="${\ $img->('about-couple.jpg')}" alt="Пара в шлемах со скутером на улице Нячанга" width="900" height="1125" decoding="async">
    <figure class="art__pol art__pol--b"><img src="${\ $img->('about-keys.jpg')}" alt="Передача ключей от арендованного байка" width="800" height="800" decoding="async"><figcaption>и катаетесь</figcaption></figure>
    <span class="art__pin art__pin--b">${\ logo_mark()}</span>
  </div>
</div></section>};
}

# первый экран главной: слева виды байков и хит, справа заголовок и вырезанный байк поверх надписи NHA TRANG
sub hero_html {
  my @all = @_;
  my (undef, @cats) = cat_list();
  my $chev = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m9 6 6 6-6 6"/></svg>';
  my $nav = join '', map { qq{<a href="$_->{url}">$_->{title} $chev</a>} } @cats[0 .. ($#cats < 7 ? $#cats : 7)];
  # слайдер популярных моделей внизу колонки: только с настоящими фото, максимум 8
  my @hits = grep { $_->{popular} && (photos($_))[0] ne 'placeholder.png' } @all; @hits = ($all[0]) unless @hits;
  @hits = @hits[0 .. 7] if @hits > 8;
  my $slides = join '', map {
    my $lic = $_->{license} eq 'none' ? '<i>Без прав</i>' : '';
    qq{<a class="hero__hit" href="${\ u("/arenda/$_->{slug}/")}"><span class="hero__hit-im"><img src="${\ img_url($_)}" alt="${\ esc($_->{name})}" width="900" height="600" decoding="async"><span class="hero__hit-bd">Хит</span></span><span class="hero__hit-tx"><span class="hero__hit-n"><span class="hero__hit-t">${\ esc($_->{name})}</span>$lic</span><span class="hero__hit-p">${\ vnd($_->{p1})} <small>/ день</small></span></span></a>}
  } @hits;
  my $hnav = @hits > 1 ? qq{<div class="hero__dots" data-hits-dots>} . join("", map { qq{<button type="button" aria-label="Модель $_ из } . scalar(@hits) . qq{"></button>} } 1 .. @hits) . "</div>" : "";
  my $min = vnd(min_p(@BIKES)); my $c = scalar @BIKES;
  my $n = "$c\x{a0}" . ($c % 10 == 1 && $c % 100 != 11 ? 'модели' : 'моделей');   # «из 19 моделей», «из 21 модели»
  return <<"H";
<section class="hero"><div class="hero__grid">
  <aside class="hero__side">
    <nav class="hero__cats" aria-label="Виды байков">$nav</nav>
    <div class="hero__hits" data-hits aria-roledescription="карусель" aria-label="Популярные модели"><div class="hero__hits-track" data-hits-track><div class="hero__hits-row">$slides</div></div>$hnav</div>
  </aside>
  <div class="hero__main">
    <span class="hero__word" aria-hidden="true">MYBIKE</span>
    <div class="hero__bike"><span class="hero__beam" aria-hidden="true"></span><img src="${\ u('/assets/img/hero-bike.webp')}" alt="Скутер Honda PCX 160 в аренду в Нячанге" width="958" height="876" fetchpriority="high"></div>
    <div class="hero__txt">
      <h1 class="hero__h1">Аренда скутеров<br>и мотоциклов<br><span class="hl">в Нячанге</span></h1>
      <p class="hero__sub">Бесплатно привезём байк по вашему адресу: выбирайте из $n от $min в день, в том числе без прав</p>
      <a class="btn btn--orange btn--lg hero__btn" href="#catalog">Выбрать байк</a>
    </div>
  </div>
</div></section>
H
}

# ------------------------------------------------------------ pages
sub build_home {
  my @all = sort { $a->{rank} <=> $b->{rank} || $a->{p1} <=> $b->{p1} } @BIKES;
  # к основным вопросам добавляем два про бронь со страницы FAQ — сетка вопросов ровная, 5 рядов по 2
  my %seen = map { $_->[0] => 1 } @FAQ_MAIN;
  my @home_faq = (@FAQ_MAIN, grep { !$seen{$_->[0]} && $_->[0] =~ /^(?:Можно ли вернуть байк в другом месте|Можно ли отменить бронь)\?$/ } map { @{ $_->{faq} } } grep { $_->{faq} } @PAGES);
  my ($popular, @pop) = popular_block(@all);
  # блок отзывов на главной скрыт, пока нет настоящих отзывов
  my $reviews = join '', map { qq{<figure class="review"><div class="review__stars">${\ join '', map { icon('star') } 1..5}</div><blockquote>$_->[2]</blockquote><figcaption><b>$_->[0]</b><span>$_->[1]</span></figcaption></figure>} } @REVIEWS;
  my $body = <<"H";
${\ hero_html(@all)}

<section class="section section--tight">
  <div class="container">
    <div class="head"><h2 class="h2">Выберите свой<br><span class="hl">идеальный байк</span></h2><p class="head__p">Скутеры и мотоциклы для любых поездок по Нячангу — от лёгких городских моделей до мощных байков для путешествий.</p></div>
    ${\ cat_bento()}
  </div>
</section>

<section class="section section--grey" id="catalog">
  <div class="container">
    $popular
  </div>
</section>

<section class="section">
  <div class="container">
    ${\ included_html('Всё включено<br><span class="hl">Без доплат</span>', 'Мы изучили все прокаты Нячанга и собрали лучшие условия рынка в одном месте')}
  </div>
</section>

<section class="section steps-sec">
  <div class="container">
    <h2 class="h2">Арендуйте байк за несколько <span class="hl">простых шагов</span></h2>
    <div class="steps-wrap">
      <div class="steps-wrap__media"><img src="${\ u('/assets/img/cats/xmax300.jpg')}" alt="Байк MYBIKE" width="800" height="800" loading="lazy" decoding="async"></div>
      ${\ steps_html()}
    </div>
  </div>
</section>

${\ about_html()}


${\ faq_bento(@home_faq)}
${\ cta_block()}
H
  page(
    path=>'/', priority=>'1.0', bodyclass=>'home',
    title=>'Аренда байков в Нячанге — скутеры от 100 000 ₫, доставка бесплатно | MYBIKE',
    desc=>'Аренда скутеров и мотоциклов в Нячанге: ' . scalar(@BIKES) . ' моделей, есть байки без прав (50cc). Без залога паспорта, бесплатная доставка по вашему адресу, 2 шлема в комплекте. Цены от 100 000 ₫.',
    body=>$body, ld=>[ faq_ld(@home_faq), itemlist_ld('Популярные байки в аренду в Нячанге', @pop) ],
  );
}

sub itemlist_ld {
  my ($name, @b) = @_; my $i = 0;
  return +{ '@type'=>'ItemList', name=>$name, numberOfItems=>scalar @b,
    itemListElement=>[ map { +{ '@type'=>'ListItem', position=>++$i, url=>abs_url("/arenda/$_->{slug}/"), name=>$_->{name} } } @b ] }
}

sub build_catalog {
  my @all = sort { $a->{rank} <=> $b->{rank} || $a->{p1} <=> $b->{p1} } @BIKES;
  my $body = <<"H";
<section class="section section--top">
  <div class="container">
    <h1 class="h1">Каталог байков в аренду в Нячанге</h1>
    <p class="lead">${\ scalar @BIKES} моделей: мопеды без прав, скутеры 110–160 см³, макси-скутеры, мотоциклы и электроскутеры. Фильтруйте по правам и мощности — цена за ваш срок считается сразу.</p>
  </div>
</section>
<section class="section section--grey section--tight" id="models"><div class="container">${\ catalog_block(bikes=>\@all, full=>1, h=>'h2')}</div></section>
${\ cta_block()}
H
  page(path=>'/katalog/', priority=>'0.9', bodyclass=>'catalog-page',
    title=>'Каталог байков в аренду в Нячанге — цены на все модели | MYBIKE',
    desc=>'Все байки в аренду в Нячанге с ценами: Honda PCX, Vision, Air Blade, Yamaha NVX, XMAX, мопеды 50cc без прав и электроскутеры. Фильтр по правам и мощности.',
    crumbs=>[['Главная','/'],['Каталог','/katalog/']], body=>$body,
    ld=>[ itemlist_ld('Каталог байков MYBIKE', @all) ]);
}

sub build_category {
  my $c = shift;
  my @b = filter_bikes($c->{filter});
  my $sections = join '', map { qq{<h2>$_->[0]</h2>${\ fill($_->[1])}} } @{ $c->{sections} };
  # колонка слева: переход между подборками; «Все скутеры» показываем только на её собственной странице
  my $links = qq{<a class="chip chip--all" href="${\ u('/katalog/')}">Весь каталог <i>${\ scalar @BIKES}</i></a>} . join '', map {
    my $on = $_->{slug} eq $c->{slug}; my $n = () = filter_bikes($_->{filter});
    qq{<a class="chip${\ ($on ? ' is-active' : '')}" href="${\ u("/$_->{slug}/")}"${\ ($on ? ' aria-current="page"' : '')}>$_->{chip} <i>$n</i></a>}
  } grep { $_->{slug} ne 'arenda-skutera' || $c->{slug} eq 'arenda-skutera' } @CATEGORIES;
  my $body = <<"H";
<section class="section section--top">
  <div class="container">
    <h1 class="h1">$c->{h1}</h1>
    <p class="lead">${\ fill($c->{lead})}</p>
  </div>
</section>
<section class="section section--tight" id="models"><div class="container">${\ catalog_block(bikes=>\@b, full=>0, links=>$links, h=>'h2')}</div></section>
<section class="section section--grey"><div class="container">${\ included_html('Что входит в аренду')}</div></section>
<section class="section"><div class="container text">$sections</div></section>
<section class="section section--grey"><div class="container faq-wrap"><div><h2 class="h2">Вопросы и ответы</h2></div>${\ faq_html(@{ $c->{faq} })}</div></section>
${\ cta_block()}
H
  page(path=>"/$c->{slug}/", priority=>'0.9', bodyclass=>'catalog-page cat-page', title=>$c->{title}, desc=>$c->{desc},
    crumbs=>[['Главная','/'],['Каталог','/katalog/'],[$c->{h1}, "/$c->{slug}/"]], body=>$body,
    ld=>[ faq_ld(@{ $c->{faq} }), itemlist_ld($c->{h1}, @b),
          { '@type'=>'OfferCatalog', name=>$c->{h1}, itemListElement=>[ map { +{ '@type'=>'Offer', price=>$_->{p7}, priceCurrency=>'VND', itemOffered=>{ '@id'=>abs_url("/arenda/$_->{slug}/#product") } } } @b ] } ]);
}
sub lc_first { my $s = shift; lcfirst $s }

sub build_bike {
  my $b = shift;
  my @faq = (
    ["Нужны ли права для аренды $b->{name}?", lic_text($b) . ($b->{license} ne 'none' ? ' Нет прав? Посмотрите <a href="{base}/arenda-bajka-bez-prav/">байки без прав</a>.' : '')],
    ["Сколько стоит аренда $b->{name} в Нячанге?", "При аренде на 1–6 дней — " . vnd($b->{p1}) . " в день, на 7–29 дней — " . vnd($b->{p7}) . " в день, на месяц — " . vnd($b->{pm}) . ". Доставка, 2 шлема и дождевики включены."],
    ["Нужно ли оставлять паспорт в залог за $b->{name}?", 'Нет. Паспорт остаётся у вас — для договора нужно только фото паспорта со штампом о въезде.'],
    ["Можно ли ездить на $b->{name} вдвоём?", $b->{seats} >= 2 ? "Да, $b->{name} двухместный, в комплекте два шлема." : 'Нет, байк одноместный.'],
    ["Какой расход топлива у $b->{name}?", $b->{cc} ? "Около $b->{fuel}, бак $b->{tank}." : "$b->{fuel}. Зарядное устройство выдаём вместе с байком."],
  );
  my %spec = (
    'Тип'=>$b->{type}, 'Объём двигателя'=>cc_label($b), 'Мощность'=>$b->{power}, 'Год выпуска'=>$b->{year},
    'Коробка'=>$b->{gearbox}, 'Макс. скорость'=>"$b->{speed} км/ч", ($b->{cc} ? ('Бак'=>$b->{tank}, 'Расход топлива'=>$b->{fuel}) : ('Батарея'=>$b->{tank}, 'Запас хода'=>$b->{fuel} =~ s/^Запас хода //r)),
    'Вес'=>$b->{weight}, 'Мест'=>$b->{seats}, 'Багажник'=>$b->{trunk}, 'ABS'=>($b->{abs} ? 'Есть' : 'Нет'), 'Права'=>($b->{license} eq 'none' ? 'Не нужны' : $b->{license} eq 'A1' ? 'Категория A1 или A' : 'Категория A'),
  );
  # тип, объём и год уже стоят под названием, здесь не повторяем
  my @order = ('Мощность','Макс. скорость','Коробка', ($b->{cc} ? ('Бак','Расход топлива') : ('Батарея','Запас хода')), 'Вес','Мест','Багажник','ABS','Права');
  my $specs = join '', map { qq{<div><dt>$_</dt><dd>${\ esc($spec{$_})}</dd></div>} } @order;
  my $about = join '', map { my $t = $_; $t =~ s/(\d+-\p{L}+)/<span class="nw">$1<\/span>/g; "<p>$t</p>" } @{ $b->{about} };
  my $pros = join '', map { qq{<li>$_</li>} } @{ $b->{pros} };
  # условия по залогу и повреждениям задаёт владелец байка: поля deposit и damage в data/bikes.pl, пока их нет, стоит общий текст
  my $rules = join '', map { qq{<div class="rule"><span class="rule__ic">${\ icon($_->[0])}</span><h3>$_->[1]</h3><p>$_->[2]</p></div>} } (
    ['coinf', 'Залог', 'Паспорт остаётся у вас. ' . ($b->{deposit} ? "Денежный залог за этот байк: $b->{deposit}" : 'Денежный залог зависит от модели, сумму назовём до брони')],
    ['shieldf', 'Повреждения', $b->{damage} || 'Условия по царапинам и ремонту у каждого байка свои, расскажем о них до брони'],
    ['wrenchf', 'Поломка', 'Напишите нам в Telegram или WhatsApp, бесплатно привезём замену в черте города. Если поломка не по вашей вине, ремонт за наш счёт'],
  );
  # галерея: первое фото студийное (стоит поверх крупного названия модели), остальные — во всю рамку
  my @ph = photos($b);
  my $alt = esc("$b->{name} в аренду в Нячанге");
  my $thumbs = @ph > 1 ? qq{<div class="bp__thumbs">${\ join '', map { qq{<button type="button" class="bp__thumb${\ ($_ ? '' : ' is-on')}" data-gal-thumb="$_" aria-label="Фото ${\ ($_ + 1)}"><img src="${\ photo_url($ph[$_])}" alt="" width="150" height="100" loading="lazy"></button>} } 0 .. $#ph}</div>} : '';
  my $arrows = @ph > 1 ? qq{<button type="button" class="bp__nav bp__nav--prev" data-gal-step="-1" aria-label="Предыдущее фото">${\ icon('arrow')}</button><button type="button" class="bp__nav" data-gal-step="1" aria-label="Следующее фото">${\ icon('arrow')}</button>} : '';
  my $badges = ($b->{license} eq 'none' ? '<span class="badge badge--green">Без прав</span>' : '') . ($b->{popular} && $b->{rank} <= 2 ? '<span class="badge badge--orange">Хит</span>' : '') . ($b->{abs} ? '<span class="badge badge--ink">ABS</span>' : '');
  # крупное название модели за байком: размер подбирается по ширине букв, чтобы строка заняла всю рамку
  my ($word, $fs) = ghost_word($b);
  my $empty = $ph[0] eq 'placeholder.png';   # своего фото ещё нет: общая заглушка без названия на фоне
  my $ghost = qq{<span class="bp__word" style="font-size:${fs}cqi" aria-hidden="true">$word</span>};
  my $facts = join '', map { "<div><dt>$_->[1]</dt><dd>$_->[0]</dd></div>" } grep { $_->[0] } (
    [$b->{power} =~ /([\d,]+) л\.с\./ ? "$1 л.с." : $b->{power} =~ /([\d,]+ кВт)/ ? $1 : '', 'мощность'],
    ["$b->{speed} км/ч", 'скорость'],
    $b->{cc} ? [$b->{tank}, 'бак'] : [$b->{fuel} =~ /(\d+ км)/ ? $1 : '', 'запас хода'],
    $b->{trunk} =~ /(\d+ л)\b/ ? [$1, 'багажник'] : [$b->{weight}, 'вес'],
  );
  s/(\d) (?=\S)/$1\x{a0}/g for $facts;
  my $days = $CARD_DAYS;
  my $per = r100(rate($b, $days));
  my @similar = similar_for($b->{slug}, $b->{group}, $b->{p1});
  my $sim = join '', map { bike_card($_, h=>'h3', sfx=>'-s') } @similar;
  my ($cat) = grep { my $f = $_->{filter}; $f->{groups} && @{ $f->{groups} } == 1 && $f->{groups}[0] eq $b->{group} } @CATEGORIES;
  my $catlink = $cat ? [$cat->{chip}, "/$cat->{slug}/"] : ['Каталог', '/katalog/'];
  my $tot = cost($b, $days);
  my $lic = $b->{license};
  my $incl = join '', map { "<li>$_</li>" } 'Доставка и возврат по Нячангу', '2 шлема и 2 дождевика', 'Держатель для телефона и замок', 'Документы на байк и страхование ответственности', 'Замена при поломке', 'Поддержка на русском в Telegram и WhatsApp';
  my $dw = plural($days, 'день', 'дня', 'дней');
  my $body = <<"H";
<section class="bp">
  <div class="container">
    <div class="bp__card" data-product data-bike data-p1="$b->{p1}" data-p7="$b->{p7}" data-pm="$b->{pm}" data-slug="$b->{slug}" data-days="$days">
      <div class="bp__head">
        <div class="bp__top"><h1 class="bp__title${\ (length $b->{name} > 20 ? ' bp__title--long' : '')}"><b class="bp__name">$b->{name}</b> <span>$b->{type} · ${\ cc_label($b)} · $b->{year}<i class="bp__geo"> · аренда в Нячанге</i></span></h1>${\ ($badges ? qq{<div class="bp__badges">$badges</div>} : '')}</div>
        <div class="bp__price"><b data-perday>${\ vnd($per)}</b><span>в день</span><s data-pold${\ ($per < $b->{p1} ? '' : ' hidden')}>${\ vnd($b->{p1})}</s></div>
      </div>
      <div class="bp__photo">
        <div class="bp__stage${\ ($empty ? ' is-photo' : '')}" data-gal data-photos="${\ esc(join ' ', map { photo_url($_) } @ph)}">$ghost<img src="${\ img_url($b)}" alt="$alt" width="900" height="600" fetchpriority="high" data-gal-main>$arrows</div>
        $thumbs
      </div>
      <div class="bp__info">
        <div class="bp__tabs" role="tablist">
          <button type="button" role="tab" class="is-on" aria-selected="true" data-tab="0">О байке</button>
          <button type="button" role="tab" aria-selected="false" data-tab="1">Характеристики</button>
          <button type="button" role="tab" aria-selected="false" data-tab="2">Входит</button>
          <button type="button" role="tab" aria-selected="false" data-tab="3">Условия</button>
        </div>
        <div class="bp__panel" role="tabpanel" data-panel="0"><p>$b->{short}</p><dl class="bp__facts">$facts</dl></div>
        <div class="bp__panel" role="tabpanel" data-panel="1" hidden><dl class="bp__specs">$specs</dl></div>
        <div class="bp__panel" role="tabpanel" data-panel="2" hidden><ul class="bp__list">$incl</ul></div>
        <div class="bp__panel" role="tabpanel" data-panel="3" hidden><ul class="bp__list"><li>${\ lic_text($b)}</li><li>Документы: фото паспорта со штампом о въезде${\ ($lic ne 'none' ? ', права категории ' . ($lic eq 'A1' ? 'A1/A' : 'A') . ' и МВУ' : '')}. Паспорт остаётся у вас</li><li>Оплата: рубли на карту РФ, донги, доллары, USDT</li>${\ ($b->{cc} ? '<li>Бензин не входит в стоимость, верните байк с тем же уровнем топлива</li>' : '')}</ul></div>
      </div>
      <dl class="bp__facts bp__facts--m">$facts</dl>
      <div class="bp__buy">
        ${\ term_row($days)}
        <div class="ptiers" role="group" aria-label="Цена за день по сроку">${\ price_tiers($b, $days)}</div>
        <div class="bp__total"><span data-sum-label>Итого за $dw</span><b data-total>${\ vnd($tot)}</b></div>
        <div class="bp__btns">
          <a class="btn btn--tg" href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg" aria-label="Спросить в Telegram">${\ icon('telegram')} Telegram</a>
          <button class="btn btn--orange" type="button" data-book="$b->{slug}" data-goal="book_open">Забронировать</button>
        </div>
        <p class="bp__note">Привезём к вам бесплатно</p>
      </div>
    </div>
  </div>
</section>
<section class="section section--about"><div class="container faq-wrap"><div><h2 class="h2">Подробнее о&nbsp;$b->{name}</h2></div><div class="bp__about">$about<p><b>Кому подойдёт:</b> ${\ lcfirst $b->{suits}}</p><ul class="bp__pros">$pros</ul></div></div></section>
<section class="section section--rules"><div class="container"><h2 class="h2">Залог, повреждения и поломка</h2><div class="rules">$rules</div></div></section>
<section class="section"><div class="container faq-wrap"><div><h2 class="h2">Вопросы о $b->{name}</h2></div>${\ faq_html(@faq)}</div></section>
<section class="section section--grey"><div class="container"><div class="rail" data-rail>
  <div class="head"><h2 class="h2">Похожие байки</h2><div class="rail__nav"><button class="rail__btn rail__btn--prev" type="button" data-rail-prev aria-label="Предыдущие модели">${\ icon('arrow')}</button><button class="rail__btn" type="button" data-rail-next aria-label="Следующие модели">${\ icon('arrow')}</button></div></div>
  <div class="rail__track" data-rail-track>$sim</div>
  <div class="rail__more"><a class="btn btn--dark btn--lg" href="${\ u($catlink->[1])}">Смотреть все ${\ icon('arrow')}</a></div>
</div></div></section>
${\ cta_block("Забронируйте $b->{name} сейчас", 'Привезём к вам бесплатно в удобное время', $b)}
H
  page(path=>"/arenda/$b->{slug}/", priority=>'0.8', bodyclass=>'bike-page',
    title=>"Аренда $b->{name} в Нячанге — от " . vnd($b->{p7}) . "/день, с доставкой",
    desc=>"Аренда $b->{name} в Нячанге: " . vnd($b->{p1}) . " в день, " . vnd($b->{pm}) . " в месяц. " . lic_label($b->{license}) . ". Бесплатная доставка по вашему адресу, без залога паспорта, 2 шлема в комплекте.",
    crumbs=>[['Главная','/'], ['Каталог','/katalog/'], ($cat ? $catlink : ()), [$b->{name}, "/arenda/$b->{slug}/"]], body=>$body,
    ld=>[ product_ld($b), faq_ld(@faq) ]);
}
sub similar_for {
  my ($slug, $group, $bp) = @_;
  my %seen;
  my @s = grep { !$seen{$_->{slug}}++ }
    (sort({ $a->{rank} <=> $b->{rank} } grep { $_->{group} eq $group && $_->{slug} ne $slug } @BIKES),
     sort({ abs($a->{p1} - $bp) <=> abs($b->{p1} - $bp) } grep { $_->{group} ne $group } @BIKES));
  @s[0..5];
}
sub urlenc { my $s = shift; utf8::encode($s); $s =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord $1)/ge; $s }

# «Как арендовать»: съёмка с дрона, прокрутка везёт байк по одной дороге через четыре шага
sub build_how {
  my $p = shift;
  # страница собрана из блоков главной: бежевый первый экран с байком, плитки как в «Всё включено», чёрная плитка вопросов
  my $cal = join '', map { my $c = $_ == 9 || $_ == 15 ? 'on' . ($_ == 9 ? ' a' : ' z') : $_ > 9 && $_ < 15 ? 'mid' : ''; qq{<i class="$c"><b>$_</b></i>} } 4 .. 17;
  my $im = sub { my ($f, $w, $h) = @_; qq{<img src="${\ u("/assets/img/$f")}" alt="" width="$w" height="$h" loading="lazy" decoding="async">} };
  my $pol = sub { my ($f, $w, $h, $t) = @_; qq{<figure class="hw-pol">${\ $im->($f, $w, $h)}<figcaption>$t</figcaption></figure>} };
  my @st = (
    ['scooter',  'Выберите<br> байк', 'В каталоге есть фильтр по правам, мощности и бюджету. Цена за ваш срок видна сразу', qq{<div class="hw-bike">${\ $im->('three-bikes.jpg', 900, 556)}</div>}, qq{<a class="btn btn--orange btn--block" href="${\ u('/katalog/')}">Открыть каталог</a>}],
    ['calendar', 'Укажите даты<br> и адрес', 'Оставьте заявку на сайте или напишите в Telegram или WhatsApp, и мы подтвердим бронь', qq{<div class="mcal"><s>пн</s><s>вт</s><s>ср</s><s>чт</s><s>пт</s><s>сб</s><s>вс</s>$cal</div>}],
    ['check',    'Получите<br> байк', 'Привезём к вам, или заберёте сами. Вместе осмотрим байк, снимем видео и подпишем договор на русском', $pol->('about-keys.jpg', 800, 800, 'ключи у вас')],
    ['key',      'Катайтесь<br> и возвращайте', 'Напишите, где и когда забрать байк, и курьер приедет сам. Топлива оставьте столько же, сколько было', $pol->('how-ride.jpg', 900, 756, 'и в путь')],
  );
  my $steps = join '', map { qq{<li class="inc hw-st"><span class="step__ic" aria-hidden="true">${\ icon($_->[0])}</span><h3 class="inc__t">$_->[1]</h3><p>$_->[2]</p><div class="inc__art" aria-hidden="true">$_->[3]</div>${\ ($_->[4] // '')}</li>} } @st;
  my $lic = q{<svg class="art-svg" viewBox="0 0 260 170"><g transform="rotate(7 196 84)"><rect x="142" y="22" width="96" height="128" rx="12" fill="#2B2B2B"/><rect x="150" y="30" width="80" height="112" rx="8" fill="none" stroke="#FF6B2C" stroke-opacity=".45" stroke-width="1.5"/><text x="190" y="94" text-anchor="middle" fill="#fff" font-size="21" font-weight="800" letter-spacing="1.5">МВУ</text></g><g transform="rotate(-6 92 88)"><rect x="12" y="36" width="162" height="104" rx="14" fill="#FFF1EA" stroke="#FFD9C7" stroke-width="1.5"/><rect x="26" y="52" width="46" height="58" rx="8" fill="#fff"/><circle cx="49" cy="73" r="9" fill="#FF6B2C"/><path d="M34 104c2-10 8-14 15-14s13 4 15 14z" fill="#FF6B2C"/><rect x="84" y="56" width="42" height="6" rx="3" fill="#E9CFC2"/><rect x="84" y="69" width="32" height="6" rx="3" fill="#E9CFC2"/><rect x="26" y="120" width="74" height="6" rx="3" fill="#E9CFC2"/><rect x="126" y="86" width="36" height="40" rx="10" fill="#FF6B2C"/><text x="144" y="114" text-anchor="middle" font-size="23" font-weight="800" fill="#fff">A</text></g></svg>};
  my %seen; my @faq = grep { !$seen{$_->[0]}++ } @{ $p->{faq} || [] }, grep { $_->[0] =~ /^(?:Можно ли вернуть байк в другом месте|Можно ли ездить вдвоём|Что входит в стоимость|Нужно ли оставлять паспорт в залог|Доставка действительно бесплатная|Что делать, если байк сломался|Нужны ли права, чтобы арендовать байк в Нячанге)\?$/ } @FAQ_MAIN, map { @{ $_->{faq} } } grep { $_->{faq} } @PAGES;
  my $body = <<"H";
<section class="hw-hero"><div class="container hw-hero__in">
  <span class="hero__word" aria-hidden="true">MYBIKE</span>
  <div class="hw-hero__tx"><h1 class="hero__h1">Как арендовать байк <span class="hl">в Нячанге</span></h1>
    <p class="hero__sub">Оставляете заявку на сайте, и мы привозим байк к вам, или забираете его сами. Паспорт остаётся у вас</p>
    <div class="hw-hero__b"><a class="btn btn--orange btn--lg" href="${\ u('/katalog/')}">Выбрать байк</a><a class="btn btn--tg btn--lg" href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg">${\ icon('telegram')} Написать нам</a></div></div>
  <img class="hw-hero__bike" src="${\ u('/assets/img/hero-bike.webp')}" alt="Скутер Honda PCX 160" width="958" height="876" fetchpriority="high">
</div></section>
<section class="section"><div class="container">
  <div class="head"><h2 class="h2">Всего четыре шага<br><span class="hl">до байка</span></h2><p class="head__p">От выбора модели до возврата. Если удобнее, напишите нам, и мы пройдём их вместе с вами</p></div>
  <ol class="hw-sts">$steps</ol>
</div></section>
<section class="section section--grey about-sec hw-prep"><div class="container">
  <div class="head"><h2 class="h2">Что <span class="hl">подготовить</span></h2></div>
  <ul class="hw-pr">
    <li class="inc"><h3 class="inc__t">Фото паспорта</h3><p>Со штампом о въезде во Вьетнам, для договора</p><div class="inc__art" aria-hidden="true">${\ inc_art('passport')}</div></li>
    <li class="inc hw-lic"><h3 class="inc__t">Права категории A и МВУ</h3><p>Нужны для байков от 110 см³, для 50 см³ и электро не нужны. <a href="${\ u('/prava-vo-vetname/')}">Подробнее о правах</a></p><div class="inc__art" aria-hidden="true">$lic</div></li>
    <li class="inc"><h3 class="inc__t">Адрес или самовывоз</h3><p>Привезём байк к вам, или заберёте сами. Для связи нужен ваш Telegram или WhatsApp</p><div class="inc__art" aria-hidden="true">${\ inc_art('truck')}</div></li>
  </ul>
</div></section>
<section class="section"><div class="container pay">
  <div class="pay__l"><h2 class="h2">Рубли, донги, <span class="hl">доллары</span></h2><p>Перевод на карту российского банка, наличные донги или доллары, USDT. Долгую аренду можно оплачивать помесячно</p><div class="pay__art" aria-hidden="true">${\ inc_art('card')}</div></div>
  <div class="pay__r"><div class="inc"><span class="step__ic" aria-hidden="true">${\ icon('calendar')}</span><h3 class="inc__t">Хотите продлить</h3><p>Напишите нам в Telegram в любой момент, и мы продлим аренду</p></div><div class="inc"><span class="step__ic" aria-hidden="true">${\ icon('wrench')}</span><h3 class="inc__t">Что-то случилось в дороге</h3><p>Прокол, поломка или ДТП: сразу пишите или звоните, мы на связи и подскажем, что делать</p></div></div>
</div></section>
${\ faq_bento(@faq)}
${\ cta_block()}
H
  page(path=>"/$p->{slug}/", priority=>'0.6', bodyclass=>'info-page how-page', title=>$p->{title}, desc=>$p->{desc},
    crumbs=>[['Главная','/'],[$p->{h1}, "/$p->{slug}/"]], body=>$body, ld=>[ faq_ld(@faq) ]);
}

sub build_delivery {
  my $p = shift;
  # каркас и плитки те же, что на «Как арендовать»; своё здесь только карта зон
  # точки на схеме в порядке @DELIVERY: подпись, x, y, маршрут от байка (координаты в поле 620×560)
  my @pt = (
    ['Центр',       352, 172, 'M286 236H352V172'],
    ['Север',       372, 62,  'M286 236V112H372V62'],
    ['Вокзалы',     208, 172, 'M286 236V172H208'],
    ['Юг',          412, 288, 'M286 236V288H412'],
    ['Бай Дай',     318, 400, 'M286 236V400H318'],
    ['Аэропорт',    372, 492, 'M286 236V492H372'],
  );
  my ($rows, $pins, $ways) = ('', '', '');
  for my $i (0 .. $#DELIVERY) {
    my ($place, $price) = @{ $DELIVERY[$i] };
    my ($name, $near) = split /,\s*/, $place, 2;   # «Центр Нячанга, набережная Чан Фу»: место и ориентир
    my $n = $i + 1;
    my ($main, $else) = split /,\s*(?=иначе)/, $price, 2;
    $rows .= qq{<li><input type="radio" name="dz" id="dz$n"${\ ($i ? '' : ' checked')}><label for="dz$n"><span class="dz__n"><b>$name</b>${\ ($near ? '<small>' . ucfirst($near) . '</small>' : '')}</span><span class="dz__p"><b>$main</b>${\ ($else ? "<small>$else</small>" : '')}</span></label></li>};
    my $q = $pt[$i] or next;
    $pins .= sprintf qq{<label class="dz__pin dz__pin--$n" for="dz$n" style="left:%.2f%%;top:%.2f%%" aria-hidden="true"><i></i><span>$q->[0]</span></label>}, $q->[1] / 6.2, $q->[2] / 5.6;
    $ways .= qq{<path class="dz__way dz__way--$n" d="$q->[3]"/>};
  }
  my $im = sub { my ($f, $w, $h) = @_; qq{<img src="${\ u("/assets/img/$f")}" alt="" width="$w" height="$h" loading="lazy" decoding="async">} };
  my $pol = sub { my ($f, $w, $h, $t) = @_; qq{<figure class="hw-pol">${\ $im->($f, $w, $h)}<figcaption>$t</figcaption></figure>} };
  my %seen; my @faq = grep { !$seen{$_->[0]}++ } @{ $p->{faq} || [] }, grep { $_->[0] =~ /^(?:Можно ли ездить вдвоём|Что входит в стоимость|Нужно ли оставлять паспорт в залог|Что делать, если байк сломался)\?$/ } @FAQ_MAIN, map { @{ $_->{faq} } } grep { $_->{faq} } @PAGES;
  my $body = <<"H";
<section class="hw-hero dl-hero"><div class="container hw-hero__in">
  <span class="hero__word" aria-hidden="true">MYBIKE</span>
  <div class="hw-hero__tx"><h1 class="hero__h1">Бесплатная доставка байка <span class="hl">по Нячангу</span></h1>
    <p class="hero__sub">Привезём байк туда, где вы находитесь, и заберём там, где вам удобно. А если вам по пути, заберёте сами</p>
    <div class="hw-hero__b"><a class="btn btn--orange btn--lg" href="${\ u('/katalog/')}">Выбрать байк</a><a class="btn btn--tg btn--lg" href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg">${\ icon('telegram')} Написать нам</a></div></div>
  <img class="hw-hero__bike" src="${\ u('/assets/img/delivery-bike.webp')}" alt="Скутер Honda PCX 160 с двумя шлемами и меткой на карте" width="1000" height="1036" fetchpriority="high">
</div></section>
<section class="section"><div class="container">
  <div class="head"><h2 class="h2">Куда <span class="hl">привозим</span></h2><p class="head__p">Выберите место на карте или в списке, и сразу увидите, сколько стоит доставка</p></div>
  <div class="dz">
    <div class="dz__map"><svg viewBox="0 0 620 560" aria-hidden="true" preserveAspectRatio="xMidYMid slice">
      <path d="M436 0C416 58 398 104 396 160c-2 58 18 88 50 112 26 22-8 46-40 66-34 24-42 62-34 104 10 48 62 66 72 118h176V0z" fill="#DCEBFA"/>
      <path d="M520 214c26-18 62-10 70 14s-4 52-30 60-52-6-58-28 0-34 18-46zM520 96c12-8 30-2 32 10s-14 20-26 16-16-18-6-26z" fill="#F3F3F3"/>
      <g fill="none" stroke="#fff" stroke-linecap="round" stroke-width="14"><path d="M-10 112H372M-10 236H380M-10 400H318M-10 492H372M104-10V570M208-10V570M286-10V570"/><path d="M404-10C386 60 364 100 362 160c-2 70 14 92 50 128"/><path d="M-10 340 208 172" stroke-width="9"/></g>
      $ways
      <g transform="translate(286 236)"><circle r="25" fill="#1E1E1E"/><g transform="translate(-13 -13) scale(1.08)" fill="none" stroke="#fff" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="5.5" cy="17.5" r="2.5"/><circle cx="18.5" cy="17.5" r="2.5"/><path d="M8 17.5h7.5l2.5-7h-3M14 5h2.5l1.5 5.5M5.5 15l2-4H13"/></g></g>
    </svg>$pins</div>
    <div class="dz__side"><ul class="dz__list">$rows</ul><p class="dz__ask">Не нашли своё место? <a href="https://t.me/$SITE{telegram}" rel="nofollow" data-goal="tg">Напишите нам</a>, и мы подскажем</p></div>
  </div>
</div></section>
<section class="section section--grey about-sec hw-prep dl-ways"><div class="container">
  <div class="head"><h2 class="h2">Как получить <span class="hl">байк</span></h2></div>
  <ul class="hw-pr">
    <li class="inc"><h3 class="inc__t">Привезём к вам</h3><p>К дому, апартаментам или вокзалу. Напишите адрес и удобное время, остальное сделаем сами</p><div class="inc__art" aria-hidden="true">${\ $pol->('about-keys.jpg', 800, 800, 'ключи у вас')}</div></li>
    <li class="inc dl-air"><h3 class="inc__t">Встретим в аэропорту</h3><p>Ждём вас в Камрани с байком и шлемами. Сообщите номер рейса, и мы учтём задержку</p><div class="inc__art" aria-hidden="true">${\ $im->('delivery-airport.jpg', 1000, 750)}</div></li>
    <li class="inc"><h3 class="inc__t">Заберёте сами</h3><p>Отметьте в заявке «Заберу сам», а точный адрес и время согласуем в переписке</p><div class="inc__art dl-chat" aria-hidden="true"><span class="art-msg art-msg--me">Заберу байк сам, куда подойти?</span><span class="art-msg">Отправили точку на карте</span><span class="dl-geo">${\ icon('pin')}<b>MYBIKE</b></span></div></li>
  </ul>
</div></section>
<section class="section"><div class="container pay dl-back">
  <div class="pay__l"><h2 class="h2">Вернуть байк <span class="hl">ещё проще</span></h2><p>Напишите, где и когда его забрать, и курьер приедет сам. Это может быть другое место, не то, где вы получили байк</p><div class="pay__art" aria-hidden="true">${\ $pol->('how-ride.jpg', 900, 756, 'накатались')}</div></div>
  <div class="pay__r"><div class="inc"><span class="step__ic" aria-hidden="true">${\ icon('helmet')}</span><h3 class="inc__t">Шлемы приедут с байком</h3><p>Два шлема, дождевики, держатель для телефона и замок. Детский шлем привезём по запросу</p></div><div class="inc"><span class="step__ic" aria-hidden="true">${\ icon('check')}</span><h3 class="inc__t">Осмотрим его вместе</h3><p>На месте проверим байк, снимем видео и подпишем договор на русском</p></div></div>
</div></section>
${\ faq_bento(@faq)}
${\ cta_block()}
H
  page(path=>"/$p->{slug}/", priority=>'0.6', bodyclass=>'info-page how-page', title=>$p->{title}, desc=>$p->{desc},
    crumbs=>[['Главная','/'],[$p->{h1}, "/$p->{slug}/"]], body=>$body, ld=>[ faq_ld(@faq) ]);
}

sub build_info {
  my $p = shift;
  return build_how($p) if $p->{slug} eq 'kak-arendovat';
  return build_delivery($p) if $p->{slug} eq 'dostavka';
  my $faq = $p->{faq} ? qq{<section class="section section--grey"><div class="container faq-wrap"><div><h2 class="h2">Вопросы и ответы</h2></div>${\ faq_html(@{ $p->{faq} })}</div></section>} : '';
  my $extra = $p->{slug} =~ /^(dostavka|o-nas)$/ ? qq{<section class="section"><div class="container">${\ included_html('Что входит в аренду')}</div></section>} : '';
  my $body = <<"H";
<section class="section section--top"><div class="container text text--page">
  <h1 class="h1">$p->{h1}</h1>
  <p class="lead">${\ fill($p->{lead})}</p>
  ${\ fill($p->{body})}
</div></section>
$extra
$faq
${\ ($p->{noindex} ? '' : cta_block())}
H
  my @ld; push @ld, faq_ld(@{ $p->{faq} }) if $p->{faq};
  push @ld, { '@type'=>'Article', headline=>$p->{h1}, description=>$p->{desc}, inLanguage=>'ru', dateModified=>$TODAY, author=>{ '@id'=>abs_url('/#org') }, publisher=>{ '@id'=>abs_url('/#org') }, mainEntityOfPage=>abs_url("/$p->{slug}/") } if $p->{slug} eq 'prava-vo-vetname';
  page(path=>"/$p->{slug}/", priority=>'0.6', bodyclass=>'info-page', title=>$p->{title}, desc=>$p->{desc}, noindex=>$p->{noindex},
    crumbs=>[['Главная','/'],[$p->{h1}, "/$p->{slug}/"]], body=>$body, ld=>\@ld);
}

sub build_faq {
  my @all = (@FAQ_MAIN, map { @{ $_->{faq} } } grep { $_->{faq} } @CATEGORIES, @PAGES);
  my %seen; @all = grep { !$seen{$_->[0]}++ } @all;
  my $body = <<"H";
<section class="section section--top"><div class="container">
  <h1 class="h1">Вопросы и ответы об аренде байка в Нячанге</h1>
  <p class="lead">Собрали ответы на всё, что спрашивают перед арендой: права, документы, цены, доставка, поломки.</p>
  ${\ faq_html(@all)}
</div></section>
${\ cta_block('Остались вопросы?', 'Напишите нам — ответит живой человек')}
H
  page(path=>'/faq/', priority=>'0.7', title=>'Аренда байка в Нячанге: ответы на частые вопросы — права, цены, доставка',
    desc=>'Ответы на частые вопросы об аренде байка в Нячанге: нужны ли права, какие нужны документы, сколько стоит, как работает доставка и что делать при поломке.',
    crumbs=>[['Главная','/'],['FAQ','/faq/']], body=>$body, ld=>[ faq_ld(@all) ]);
}

sub build_404 {
  page(path=>'/404.html', noindex=>1, title=>'Страница не найдена — MYBIKE', desc=>'Страница не найдена',
    body=>qq{<section class="section section--top"><div class="container text"><h1 class="h1">Страница не найдена</h1><p class="lead">Возможно, байк уже уехал. Посмотрите весь парк:</p><p><a class="btn btn--orange" href="${\ u('/katalog/')}">Каталог байков</a></p></div></section>});
}

# ------------------------------------------------------------ static files
sub build_static {
  my $src = "$Bin/src";
  find({ no_chdir=>1, wanted=>sub {
    return unless -f $_;
    (my $rel = $_) =~ s{^\Q$src\E}{};
    make_path("$OUT" . ($rel =~ s{/[^/]+$}{}r));
    copy($_, "$OUT$rel") or die "copy $_: $!";
  }}, $src);

  my $sm = join '', map { "  <url><loc>${\ abs_url($_->[0])}</loc><lastmod>$TODAY</lastmod><priority>$_->[1]</priority></url>\n" } @SITEMAP;
  write_file('/sitemap.xml', qq{<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n$sm</urlset>\n});
  write_file('/robots.txt', "User-agent: *\nAllow: /\nDisallow: /*?\nDisallow: $B/admin/\n\nUser-agent: Yandex\nAllow: /\nDisallow: $B/admin/\nClean-param: ysclid&utm_source&utm_medium&utm_campaign&utm_content&utm_term&from&to&type\n\nSitemap: ${\ abs_url('/sitemap.xml')}\nHost: $SITE{url}\n");
  write_file('/manifest.webmanifest', $JSON->encode({ name=>'MYBIKE — аренда байков в Нячанге', short_name=>'MYBIKE', start_url=>u('/'), display=>'standalone', background_color=>'#ffffff', theme_color=>'#FF6B2C', icons=>[{ src=>u('/assets/img/favicon.svg'), sizes=>'any', type=>'image/svg+xml' }] }));

  # llms.txt — краткая выжимка для ИИ-поисковиков (GEO)
  my $bl = join '', map { '- [' . $_->{name} . '](' . abs_url("/arenda/$_->{slug}/") . '): ' . cc_label($_) . ', ' . lic_label($_->{license}) . '. ' . vnd($_->{p1}) . '/день (1–6 дн.), ' . vnd($_->{p7}) . '/день (7–29 дн.), ' . vnd($_->{pm}) . "/30 дней.\n" } sort { $a->{p1} <=> $b->{p1} } @BIKES;
  my $cl = join '', map { '- [' . $_->{h1} . '](' . abs_url("/$_->{slug}/") . '): ' . strip($_->{lead}) . "\n" } @CATEGORIES;
  my $fq = join '', map { "### $_->[0]\n${\ strip(fill($_->[1]))}\n\n" } @FAQ_MAIN;
  my $inc = join '', map { "- $_->[1]: $_->[2]\n" } @INCLUDED;
  write_file('/llms.txt', <<"T");
# MYBIKE — аренда байков в Нячанге (Вьетнам)

> Сервис аренды скутеров, мотоциклов и электроскутеров в Нячанге для русскоязычных жителей и гостей города. Без залога паспорта, бесплатная доставка по вашему адресу, 2 шлема в комплекте. Есть байки без прав (50 см³ и электро). Цены от 100 000 ₫ в день.

Контакты: Telegram https://t.me/$SITE{telegram}, WhatsApp https://wa.me/$SITE{whatsapp}, телефон $SITE{phone}, $SITE{address}. Режим работы: $SITE{hours}.

## Условия
$inc
## Подборки
$cl
## Байки и цены (₫, вьетнамские донги)
$bl
## Частые вопросы
$fq
T
}

# ------------------------------------------------------------ run
remove_tree($OUT) if -d $OUT;
make_path($OUT);
build_home();
build_catalog();
build_category($_) for @CATEGORIES;
build_bike($_) for @BIKES;
build_info($_) for @PAGES;
build_faq();
build_404();
build_static();
build_admin();
write_file('/.nojekyll', '');
printf "OK: %d страниц в sitemap, вывод в %s\n", scalar @SITEMAP, $OUT;

# ------------------------------------------------------------ админка: конфиг, сид демо-данных, версия сборки
sub build_admin {
  # config.js — публичные настройки (anon key Supabase публичный по задумке)
  my %cfg = (site_base=>$B, repo=>$SITE{repo} // '', sb_url=>$SITE{sb_url} // '', sb_key=>$SITE{sb_key} // '');
  write_file('/admin/config.js', 'window.MYBIKE_ADMIN=' . $JSON->encode(\%cfg) . ";\n");
  # index.html: версия файлов
  my $idx = "$OUT/admin/index.html";
  open my $in, '<:encoding(UTF-8)', $idx or die "$idx: $!"; my $h = do { local $/; <$in> }; close $in;
  $h =~ s/__VER__/$VER/g;
  write_file('/admin/index.html', $h);
  # seed.json — текущие модели и тексты в формате базы (стартовые данные админки)
  my @site_keys = qw(name url phone phone_raw whatsapp telegram vk email address street lat lng rub_rate usd_rate founded clients fleet_size ym ga yandex_verification google_verification);
  my $obj = sub { my ($list, @k) = @_; [ map { my $t = $_; +{ map { $k[$_] => $t->[$_] } 0..$#k } } @$list ] };
  my %content = (
    site     => { map { $_ => $SITE{$_} // '' } @site_keys },
    reviews  => $obj->(\@REVIEWS, qw(name city text)),
    faq_main => $obj->(\@FAQ_MAIN, qw(q a)),
    included => $obj->(\@INCLUDED, qw(icon title text)),
    compare  => $obj->(\@COMPARE, qw(row us them)),
    delivery => $obj->(\@DELIVERY, qw(place price time)),
    steps    => $obj->(\@STEPS, qw(title text)),
    categories => [ map { my %c = %$_; $c{sections} = $obj->($c{sections} || [], qw(h2 html)); $c{faq} = $obj->($c{faq} || [], qw(q a)); \%c } @CATEGORIES ],
    pages    => [ map { my %p = %$_; $p{faq} = $obj->($p{faq} || [], qw(q a)); $p{noindex} = $p{noindex} ? JSON::PP::true : JSON::PP::false; \%p } @PAGES ],
  );
  my @bikes = map {
    my %b = %$_; $b{id} = delete $b{slug}; $b{grp} = delete $b{group};
    $b{$_} = $b{$_} ? JSON::PP::true : JSON::PP::false for qw(abs popular);
    $b{visible} = JSON::PP::true; $b{$_} += 0 for grep { defined $b{$_} } qw(cc year seats speed p1 p7 pm rank);
    \%b
  } @BIKES;
  write_file('/admin/seed.json', $JSON->encode({ bikes=>\@bikes, content=>\%content }));
  write_file('/build.json', $JSON->encode({ built_at=>strftime('%Y-%m-%dT%H:%M:%S', gmtime) . 'Z', pages=>scalar @SITEMAP, version=>$VER }));
}
