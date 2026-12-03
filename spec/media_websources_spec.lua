package.path = './extensions/media-server/?.lua;' .. package.path
local Web = require('libs.websources')
local cjson = require('cjson')
local function provider(id)
 for _, p in ipairs(Web.SITES) do if p.id == id then return p end end
end
describe('website source adapters', function()
 it('associates a sibling poster by its exact source title without using the site logo', function()
  local result=Web.parse([[<img src="/logo.png" alt="9anime"><img src="/cover.jpg" alt="Example">
   <div><a href="/anime/example/">Example</a></div>]],'https://9anime.or.at/',provider('9anime'))
  assert.equal('https://9anime.or.at/cover.jpg',result.items[1].poster_url)
 end)
 it('merges a later poster link into an earlier title-only result', function()
  local result=Web.parse([[<a href="/anime/example/">Example</a>
   <a href="/anime/example/"><img data-src="/poster.jpg" alt="Example"></a>]],
   'https://9anime.or.at/',provider('9anime'))
  assert.equal(1,#result.items)
  assert.equal('Example',result.items[1].title)
  assert.equal('https://9anime.or.at/poster.jpg',result.items[1].poster_url)
 end)
 it('keeps homepage branding out of unrelated cards and recognizes WCO series', function()
  local result=Web.parse([[<meta property="og:image" content="/logo.jpg"><meta property="og:description" content="Homepage promotion">
   <a href="/anime/example/">Example</a><a href="/anime/other/"><img src="/other.jpg" alt="Other"></a>]],
   'https://www.wco.tv/',provider('wco'))
  assert.is_true(result.items[1].is_series)
  assert.equal('https://www.wco.tv/anime/example/',result.items[1].source_url)
  assert.is_nil(result.items[1].poster_url)
  assert.is_nil(result.items[1].overview)
  assert.equal('https://www.wco.tv/other.jpg',result.items[2].poster_url)
 end)
 it('keeps fixed adapters on their own origin and rejects empty URLs', function()
  assert.is_nil(Web.request(provider('9anime'), '', 1, 'https://elsewhere.example/a'))
  assert.is_nil(Web.absolute('https://example.org/a', ''))
  assert.is_false(Web.web('https://name:password@example.org/a'))
  assert.equal('https://9anime.or.at/?s=space%20film', Web.request(provider('9anime'), 'space film', 1).url)
 end)
 it('reads title cards, deduplicates links, and flags series rather than episodes', function()
  local result = Web.parse([[<a href='/anime/space/'><img src='/cover.jpg' alt='Space'></a><a href='/anime/space/'>Space</a>]],
   'https://9anime.or.at/', provider('9anime'))
  assert.equal(1, #result.items)
  assert.equal('https://9anime.or.at/cover.jpg', result.items[1].poster_url)
  assert.is_true(result.items[1].is_series)
 end)
 it('reads native metadata, canonical provenance, JSON-LD images, and lazy card images', function()
  local html=[[<link rel="canonical" href="/anime/space/">
   <meta property="og:description" content="A long space journey.">
   <script type="application/ld+json">{"@context":"https://schema.org","@type":"TVSeries","name":"Space","image":{"url":"/poster.webp"},"publisher":{"name":"WCO"},"description":"A long space journey."}</script>
   <a href="/anime/space/"><img data-srcset="/small.jpg 320w, /large.jpg 1280w" alt="Space"></a>]]
  local result=Web.parse(html,'https://www.wco.tv/',provider('wco'))
  assert.equal('Space',result.items[1].title)
  assert.equal('wco',result.items[1].source_id)
  assert.equal('https://www.wco.tv/small.jpg',result.items[1].poster_url)
  assert.equal('A long space journey.',result.items[1].overview)
  assert.equal('https://www.wco.tv/anime/space/',result.items[1].source_url)
  assert.equal('WCO',result.items[1].attribution)
 end)
 it('keeps each card image ahead of homepage facts and finds canonical after stylesheets', function()
  local html=[[<link rel="stylesheet" href="/site.css"><link rel="canonical" href="/catalog/space">
   <script type="application/ld+json">{"@type":"TVSeries","name":"Space","image":["/homepage.jpg","/fallback.jpg"]}</script>
   <a href="/anime/space/"><img src="/placeholder.jpg" data-srcset="/card-small.jpg 320w, /card-large.jpg 1280w" alt="Space"></a>]]
  local result=Web.parse(html,'https://www.wco.tv/',provider('wco'))
  assert.equal('https://www.wco.tv/card-small.jpg',result.items[1].poster_url)
  assert.equal('https://www.wco.tv/catalog/space',result.source_url)
 end)
 it('does not turn an og video embed page into a direct playable URL', function()
  local result=Web.parse([[<meta property="og:title" content="Space"><meta property="og:video" content="/embed/player">
   <a href="/watch/space">Watch</a>]],'https://video.example/',provider('video-page'))
  assert.equal('webpage',result.items[1].resolve)
  assert.is_nil(result.items[1].stream_urls)
 end)
 it('marks only genuinely direct media URLs as playable', function()
  local direct=Web.parse([[<a href="/watch/space.mp4?token=1">Watch</a>]],
   'https://www.wco.tv/',provider('wco'),'',true)
  assert.equal('direct',direct.items[1].resolve)
  assert.equal('https://www.wco.tv/watch/space.mp4?token=1',direct.items[1].url)
  local page=Web.parse([[<a href="/watch/space"><img data-lazy-src="/poster.jpg"></a>]],
   'https://www.wco.tv/',provider('wco'),'',true)
  assert.equal('webpage',page.items[1].resolve)
  assert.equal('https://www.wco.tv/poster.jpg',page.items[1].poster_url)
 end)
 it('resolves a generic page JSON-LD content URL without treating its embed page as media', function()
  local result=Web.parse([[<title>Space</title><video><source src="/media/space.m3u8"><source src="/media/space.mp4"></video><script type="application/ld+json">{"@type":"VideoObject","name":"Space","contentUrl":"/media/space.m3u8"}</script>]],
   'https://video.example/watch',provider('video-page'))
  assert.equal('direct',result.items[1].resolve)
  assert.equal('https://video.example/media/space.m3u8',result.items[1].url)
  assert.same({'https://video.example/media/space.m3u8','https://video.example/media/space.mp4'},result.items[1].stream_urls)
  assert.equal('video-page',result.items[1].source_id)
  assert.equal('https://video.example/watch',result.items[1].source_url)
 end)
 it('keeps a WebPage entry description and image while ignoring its name', function()
  local result=Web.parse([[<title>Space</title><script type="application/ld+json">{"@type":"WebPage","name":"Video Site","description":"A long space journey.","image":"/space.jpg"}</script>]],
   'https://video.example/watch',provider('video-page'))
  assert.equal('Space',result.title)
  assert.equal('A long space journey.',result.overview)
  assert.equal('https://video.example/space.jpg',result.poster_url)
 end)
 it('drops every trailing WCO quality badge from episode names', function()
  local result=Web.parse([[<a href="/space-episode-3">Space Episode 3 FullHD SD</a><a href="/space-episode-4">Space Episode 4 HD SD</a>]],
   'https://www.wco.tv/',provider('wco'))
  assert.equal('Space Episode 3',result.items[1].title)
  assert.equal('Space Episode 4',result.items[2].title)
 end)
 it('requests the public episode API without executing page scripts', function()
  local result = Web.parse([[<meta property='og:title' content='Watch Space - 9anime'><section class='block_area-episodes' data-series='12'></section>]],
   'https://9anime.or.at/anime/space/', provider('9anime'), '', true)
  assert.equal('Space', result.title)
  assert.equal('https://9anime.or.at/wp-json/9animetv/v1/episodes/12?active=0', result.followup.url)
 end)
 it('turns episode API fragments into ordered episodes carrying their series and poster', function()
  local result = Web.parse(cjson.encode({pages=[[<a href='https://9anime.or.at/space-episode-4/' data-number='4'>4</a><a href='/space-episode-2/' data-number='2'>2</a>]]}),
   'https://9anime.or.at/wp-json/9animetv/v1/episodes/12?active=0', provider('9anime'), '', true,
   {title='Space',poster_url='https://images.example/space.jpg'})
  assert.equal(2, #result.items)
  assert.equal(2, result.items[1].episode)
  assert.equal('episode', result.items[1].kind)
  assert.equal('Space', result.items[1].show)
  assert.equal('https://images.example/space.jpg', result.items[1].poster_url)
 end)
 it('reads KissAnime series episodes and keeps unrelated suggestions out', function()
  local result = Web.parse([[<meta property='og:title' content='Space - Watch Online Free - KissAnime'><a href='/Anime/Space/Episode-031?id=1'>Episode 031</a><a href='/Anime/Other'>Other</a>]],
   'https://kissanime.tv.in/Anime/Space', provider('kissanime'), '', true)
  assert.equal(1, #result.items)
  assert.equal(31, result.items[1].episode)
  assert.equal('Space', result.items[1].show)
 end)
 it('keeps unnumbered detail pages as pages instead of inventing episodes', function()
  local result=Web.parse([[<a href="/watch/space-special">Special</a>]],
   'https://www.wco.tv/anime/space/',provider('wco'),'',true,{title='Space'})
  assert.equal('page',result.items[1].kind)
  assert.is_true(result.items[1].is_page)
  assert.is_nil(result.items[1].episode)
 end)
 it('resolves the ordinary public player request and encoded embed URL', function()
  assert.equal('https://9anime.or.at/ajax/episode/servers?id=959', Web.embed([[<iframe src=''></iframe><script>var tsEp={episodeId:959};</script>]], 'https://9anime.or.at/space-episode-54/'))
  local encoded = require('mime').b64('https://video.example/player')
  assert.equal('https://video.example/player', Web.embed(cjson.encode({html='<div data-embed="'..encoded..'"></div>'}), 'https://9anime.or.at/ajax/episode/servers?id=959'))
 end)
 it('reads direct video sources without treating empty player attributes as a stream', function()
  assert.equal('https://video.example/movie.mp4', Web.stream([[<video src=''><source src='/movie.mp4' type='video/mp4'></video>]], 'https://video.example/player'))
  assert.equal('https://video.example/player', Web.embed([[<iframe src=''></iframe><iframe src='https://video.example/player'></iframe>]], 'https://other.example/a'))
 end)
 it('does not mistake a player help message for an unavailable video', function()
  assert.is_falsy(Web.unavailable('<title>Space</title><p>If video not available, choose another server.</p>'))
  assert.is_truthy(Web.unavailable('<h1>Video Not Available</h1><p>Contact support.</p>'))
 end)
 it('resolves MegaPlay signed playlist tokens before extractor fallback', function()
  local html=[[<script>window.MP_CFG={"qualities":{"720p":"signed token+/="},"defaultQuality":"720p","proxyBase":"https://megaplays.se/api/playlist.php?t=","malRef":""};</script>]]
  assert.equal('https://megaplays.se/api/playlist.php?t=signed%20token%2B%2F%3D',
   Web.stream(html,'https://megaplays.se/stream/s-2/819500/sub'))
 end)
 it('rejects a MegaPlay playlist endpoint on another origin', function()
  local html=[[<script>window.MP_CFG={"qualities":{"720p":"token"},"defaultQuality":"720p","proxyBase":"https://example.com/playlist?t="};</script>]]
  assert.is_nil(Web.stream(html,'https://megaplays.se/stream/s-2/819500/sub'))
 end)
 it('pages and searches KissAnime through addresses that answer directly', function()
  assert.equal('https://kissanime.tv.in/AnimeList', Web.request(provider('kissanime'), '', 1).url)
  assert.equal('https://kissanime.tv.in/AnimeList?page=3', Web.request(provider('kissanime'), '', 3).url)
  assert.equal('https://kissanime.tv.in/Search/Anime?keyword=one%20piece', Web.request(provider('kissanime'), 'one piece', 1).url)
 end)
 it('searches WCO series through its form post', function()
  local request=Web.request(provider('wco'), 'naruto', 1)
  assert.equal('https://www.wco.tv/search', request.url)
  assert.equal('POST', request.method)
  assert.equal('catara=naruto&konuara=series', request.body)
 end)
 it('decodes the WCO player script and follows its embed chain to the CDN', function()
  local mime=require('mime')
  local hidden='<iframe src="https://embed.wcostream.com/inc/embed/index.php?file=a.flv&h=1">'
  local values={}
  for i=1,#hidden do values[#values+1]='"'..mime.b64('ab'..(hidden:byte(i)+5000)..'cd')..'"' end
  local page='<script>var x = ""; var list = ['..table.concat(values,', ')..
   ']; list.forEach(function f(value) { x += String.fromCharCode(parseInt(atob(value).replace(/\\D/g,\'\')) - 5000); } ); document.write(x);</script>'
  local step=Web.next(page,'https://www.wco.tv/show-episode-1')
  assert.equal('https://embed.wcostream.com/inc/embed/index.php?file=a.flv&h=1', step.url)
  assert.equal('https://www.wco.tv/show-episode-1', step.headers.Referer)
  step=Web.next('<script>var base = "https://embed.wcostream.com/inc/embed/video-js.php";</script>',
   'https://embed.wcostream.com/inc/embed/index.php?file=a.flv&h=1')
  assert.equal('https://embed.wcostream.com/inc/embed/video-js.php?file=a.flv&h=1', step.url)
  local player='https://embed.wcostream.com/inc/embed/video-js.php?file=a.flv&h=1'
  step=Web.next('$.getJSON("/inc/embed/getvidlink.php?v=cizgi/a.mp4&embed=cizgi", function(r){})',player)
  assert.equal('https://embed.wcostream.com/inc/embed/getvidlink.php?v=cizgi/a.mp4&embed=cizgi', step.url)
  assert.equal('XMLHttpRequest', step.headers['X-Requested-With'])
  step=Web.next('{"enc":"abc_-1","server":"https://cdn.wcostream.com","hd":"","fhd":""}',step.url,player)
  assert.equal('https://cdn.wcostream.com/getvid?evid=abc_-1', step.stream)
  assert.same({'Referer: https://embed.wcostream.com/'}, step.headers)
  assert.is_nil(Web.next('{"enc":"abc","server":"https://elsewhere.example"}','https://embed.wcostream.com/x'))
 end)
 it('lists only a WCO title\'s own episodes with names and seasons', function()
  local html=[[<title>Space</title><a href="/other-show-episode-4">Other Show Episode 4</a>
   <div id="episodeList"><a href="/space-season-2-episode-3-the-moon" class="dark-episode-item" data-season="s2-0"><span>Season 2 Episode 3 The Moon</span><span>HD</span><span>SD</span></a>
   <a href="/space-episode-1-launch" class="dark-episode-item" data-season="s1-0"><span>Episode 1 Launch</span></a></div>]]
  local result=Web.parse(html,'https://www.wco.tv/anime/space',provider('wco'),'',true)
  assert.equal(2,#result.items)
  assert.equal('Episode 1: Launch',result.items[1].title)
  assert.equal(2,result.items[2].season)
  assert.equal(3,result.items[2].episode)
  assert.equal('Episode 3: The Moon',result.items[2].title)
 end)
 it('reads KissAnime tooltip posters and its episode table', function()
  local list=[[<td title='&lt;img src=&quot;/img/240/space.webp&quot; /&gt;&lt;p&gt; A trip. &lt;/p&gt;'>
   <a href="/Anime/Space">Space</a></td><td><a href="/Anime/Space/Episode-002?id=9">Episode 002</a></td>]]
  local result=Web.parse(list,'https://kissanime.tv.in/AnimeList',provider('kissanime'))
  assert.equal(1,#result.items)
  assert.equal('https://kissanime.tv.in/img/240/space.webp',result.items[1].poster_url)
  assert.equal('A trip.',result.items[1].overview)
  local page=[[<script type="application/ld+json">{"@type":"WebSite","name":"KissAnime"}</script>
   <a Class="bigChar" href="/Anime/Space-Movie">Space Movie (Sub)</a><a href="/Anime/Unrelated/Episode-001?id=1">Sidebar</a>
   <table class="listing"><tr><td><a href="/Anime/Space-Movie/Movie?id=5">Space Movie (Sub) Movie</a></td></tr></table>]]
  result=Web.parse(page,'https://kissanime.tv.in/Anime/Space-Movie',provider('kissanime'),'',true)
  assert.equal('Space Movie',result.title)
  assert.equal(1,#result.items)
  assert.equal('Space Movie',result.items[1].title)
  assert.equal('https://kissanime.tv.in/Anime/Space-Movie/Movie?id=5',result.items[1].url)
 end)
 it('explains premium-only videos', function()
  assert.truthy(Web.restricted('<h2>This Video Is for Premium Users</h2>'))
  assert.is_nil(Web.restricted('<h2>Episode 1</h2>'))
 end)
 it('cleans site decoration from titles used for metadata matching', function()
  assert.equal('Naruto: Shippuuden Movie 1',Web.clean_title('Naruto: Shippuuden Movie 1 (Sub)'))
  assert.equal('Space',Web.clean_title('Space - Watch Online Free - KissAnime'))
  assert.equal('Space',Web.clean_title('Space English Dubbed'))
 end)
end)
