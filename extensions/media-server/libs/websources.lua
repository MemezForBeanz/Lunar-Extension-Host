--- Small, bounded HTML adapters. No browser, site scripts, or global crawl.
local cjson = require('cjson')
local url = require('socket.url')
local M = {}
M.LIMIT = 100
-- A title page lists every episode; long-running shows have several hundred.
M.DETAIL_LIMIT = 2000
M.SITES = {
 { id='wco', name='WCO', kind='website', summary='Browse WCO titles and episodes. Availability depends on the website.', config={base='https://www.wco.tv/', adapter='wco'}, fields={} },
 { id='9anime', name='9anime.or.at', kind='website', summary='Browse anime, open a series, then choose an episode.', config={base='https://9anime.or.at/', adapter='9anime'}, fields={} },
 { id='kissanime', name='kissanime.tv.in', kind='website', summary='Browse and search anime, open a series, then choose an episode.', config={base='https://kissanime.tv.in/', adapter='kissanime'}, fields={} },
 { id='video-page', name='Video webpage', kind='website', summary='Add a video page or playlist URL. Embedded video is resolved on the server.', config={adapter='generic'}, fields={{id='url',label='Webpage address',cue='https://example.org/video'}} },
}
function M.web(value)
 return type(value)=='string' and value:match('^https?://[^/%s]+') ~= nil and not value:find('[%c%s]') and not value:match('^https?://[^/]*@')
end
function M.text(s)
 s=tostring(s or ''):gsub('<script.-</script>',''):gsub('<style.-</style>',''):gsub('<[^>]+>',' ')
 local entities={amp='&',quot='"',apos="'",lt='<',gt='>',nbsp=' '}
 return (s:gsub('&([%a]+);',entities):gsub('&#(%d+);',function(n)
  n=tonumber(n); if n<128 then return string.char(n) end
  if n<2048 then return string.char(192+math.floor(n/64),128+n%64) end
  if n<65536 then return string.char(224+math.floor(n/4096),128+math.floor(n/64)%64,128+n%64) end
  return ''
 end):gsub('%s+',' '):gsub('^%s+',''):gsub('%s+$',''))
end
local function entities(s)
 return (tostring(s or ''):gsub('&lt;','<'):gsub('&gt;','>'):gsub('&quot;','"'):gsub('&#0?39;',"'"):gsub('&amp;','&'))
end
function M.attrs(s)
 local out={}
 for k,quote,v in s:gmatch('([%w_:%-]+)%s*=%s*([\'"])(.-)%2') do out[k:lower()]=M.text(v) end
 return out
end
function M.absolute(base, value)
 if type(value)~='string' or value=='' then return nil end
 local absolute=url.absolute(base,value)
 return M.web(absolute) and absolute or nil
end
local function first_url(base, value)
 if type(value)~='string' then return nil end
 value=value:gsub('^%s+',''):gsub('%s+$','')
 local candidate=value:match('^([^%s,]+)') or value
 return M.absolute(base,candidate)
end
local function srcset(base, value)
 if type(value)~='string' then return nil end
 for candidate in value:gmatch('([^,]+)') do
  local address=first_url(base,candidate)
  if address then return address end
 end
end
local function image_from_attrs(base, attrs)
 local function usable(value)
  local address=first_url(base,value)
  if not address then return nil end
  local path=(url.parse(address).path or ''):lower()
  if path:find('placeholder',1,true) or path:find('transparent',1,true) or
    path:find('spacer',1,true) or path:find('blank',1,true) or path:find('1x1',1,true) then return nil end
  return address
 end
 local candidates={}
 for _,key in ipairs({'data-src','data-lazy-src','data-original','data-image','src'}) do
  local value=attrs[key]
  if value then candidates[#candidates+1]=value end
 end
 for _,value in ipairs(candidates) do
  local address=usable(value)
  if address then return address end
 end
 return srcset(base,attrs['data-srcset'] or attrs.srcset)
end
local function media_url(value)
 if type(value)~='string' then return false end
 local path=value:lower():match('^[^?#]*') or value:lower()
 return path:match('%.m3u8$') ~= nil or path:match('%.mp4$') ~= nil or path:match('%.webm$') ~= nil
end
local function json_image(base, value)
 if type(value)=='string' then return first_url(base,value) end
 if type(value)=='table' then
  if #value>0 then
   for _,entry in ipairs(value) do
    local address=json_image(base,entry)
    if address then return address end
   end
   return nil
  end
  return json_image(base,value.url or value.contentUrl or value.thumbnailUrl or value.image)
 end
end
local function json_ld(html, base)
 local facts={}
 for body in html:gmatch('<script[^>]-type=[\'"]application/ld%+json[\'"][^>]*>(.-)</script>') do
  local ok,data=pcall(cjson.decode,body)
  local entries=ok and type(data)=='table' and (data['@graph'] or data)
  if type(entries)~='table' then entries={} end
  if entries['@type'] or entries.name or entries.headline then entries={entries} end
  for _,item in ipairs(entries) do
   if type(item)=='table' then
    local kind=tostring(item['@type'] or ''):lower()
    -- The site's own WebSite/Organization entries describe the site, not the title: only
    -- their publisher counts. A page-level entry names the page or the site, so it gives no
    -- title, but its description and image are the page's own.
    local site=kind=='website' or kind=='organization'
    local page_level=site or kind=='webpage' or kind=='breadcrumblist' or kind=='collectionpage'
    if site then item={publisher=item.publisher} end
    if not facts.title and not page_level and (kind:find('movie',1,true) or kind:find('tv',1,true) or kind=='video' or item.headline or item.name) then
     facts.title=item.headline or item.name
    end
    facts.overview=facts.overview or item.description
    facts.poster_url=facts.poster_url or json_image(base,item.image or item.thumbnailUrl)
    facts.source_url=facts.source_url or first_url(base,item.url)
    local content_url=first_url(base,item.contentUrl)
    facts.playable_url=facts.playable_url or (media_url(content_url) and content_url or nil)
    local publisher=item.publisher
    if type(publisher)=='table' then facts.attribution=facts.attribution or publisher.name end
   end
  end
 end
 return facts
end
local function encode(s) return (s:gsub('[^%w%-._~]',function(c) return string.format('%%%02X',c:byte()) end)) end
local function megaplay_playlist(html, base)
 if type(html)~='string' or not html:find('MP_CFG',1,true) then return nil end
 local config=html:match('window%.MP_CFG%s*=%s*(%b{})')
 if not config then return nil end
 local ok,data=pcall(cjson.decode,config)
 if not ok or type(data)~='table' or type(data.proxyBase)~='string' or type(data.qualities)~='table' then return nil end
 local proxy=M.absolute(base,data.proxyBase)
 if not proxy then return nil end
 local host=url.parse(base).host
 if url.parse(proxy).host~=host then return nil end
 local token=data.qualities[data.defaultQuality] or data.qualities['720p'] or data.qualities['1080p'] or data.qualities['360p']
 if type(token)~='string' or token=='' then return nil end
 local suffix=type(data.malRef)=='string' and data.malRef or ''
 if suffix:find('[\r\n]') then suffix='' end
 return proxy..encode(token)..suffix
end
function M.request(provider, query, page, target)
 local config=provider.config or {}; local base=config.base or target
 if not M.web(base) then return nil,'Enter a valid HTTP or HTTPS webpage address.' end
 if target then
  if not M.web(target) then return nil,'Invalid page address.' end
  if config.base and url.parse(target).host ~= url.parse(config.base).host then return nil,'This page belongs to a different source.' end
  return {url=target}
 end
 query=query or '';page=page or 1
 if config.adapter=='wco' and query~='' then
  -- WCO's own series search is a form post; its ?s= search only returns blog posts.
  return {url=base..'search',method='POST',body='catara='..encode(query)..'&konuara=series',
   headers={['Content-Type']='application/x-www-form-urlencoded'}}
 end
 if config.adapter=='9anime' or config.adapter=='wco' then
  return {url=base..(page>1 and ('page/'..page..'/') or '')..(query~='' and ('?s='..encode(query)) or '')}
 end
 if config.adapter=='kissanime' then
  if query~='' then return {url=base..'Search/Anime?keyword='..encode(query)} end
  -- ?page=1 answers with a 301 that has no Location header.
  return {url=base..'AnimeList'..(page>1 and ('?page='..page) or '')}
 end
 return {url=base}
end
--- Strip site decoration so titles match metadata catalogues.
function M.clean_title(title)
 if type(title)~='string' then return title end
 local t=title:gsub('%s+$','')
 for _,suffix in ipairs({'%s+%-%s+Watch Online Free.*$','%s*%(Sub%)$','%s*%(Dub%)$','%s+English%s+Dubbed$','%s+English%s+Subbed$'}) do
  t=t:gsub(suffix,'')
 end
 t=t:gsub('^Watch%s+',''):gsub('%s+$','')
 return t~='' and t or title
end
--- WCO rebuilds its player HTML from base64-wrapped character codes in an inline script.
function M.unobfuscate(html)
 if type(html)~='string' then return '' end
 local mime=require('mime')
 local out={}
 for list,body in html:gmatch('var%s+[%w_$]+%s*=%s*(%b[])%s*;%s*[%w_$]+%.forEach(%b())') do
  local offset=tonumber(body:match('fromCharCode%s*%(%s*parseInt%s*%(.-%)%s*%-%s*(%d+)%s*%)'))
  if offset and body:find('atob',1,true) then
   local chars={}
   for value in list:gmatch('["\']([%w+/=]+)["\']') do
    local digits=tostring(mime.unb64(value) or ''):gsub('%D','')
    local code=tonumber(digits) and tonumber(digits)-offset
    if code and code>=0 and code<256 then chars[#chars+1]=string.char(code) end
   end
   out[#out+1]=table.concat(chars)
  end
 end
 return table.concat(out,'\n')
end
function M.metadata(html, base)
 local facts=json_ld(html,base)
 for tag in html:gmatch('<[mM][eE][tT][aA]%s+([^>]+)>') do
  local a=M.attrs(tag); local key=a.property or a.name
  key=key and key:lower()
  if key=='og:title' or key=='twitter:title' then facts.title=facts.title or a.content end
  if key=='og:description' or key=='description' or key=='twitter:description' then facts.overview=facts.overview or a.content end
  if key=='og:image' or key=='og:image:url' or key=='og:image:secure_url' or key=='twitter:image' then facts.poster_url=facts.poster_url or first_url(base,a.content) end
  if key=='og:url' then facts.source_url=facts.source_url or first_url(base,a.content) end
  if key=='og:video' or key=='og:video:url' or key=='og:video:secure_url' then
   local address=first_url(base,a.content)
   facts.playable_url=facts.playable_url or (media_url(address) and address or nil)
  end
 end
 for attributes in html:gmatch('<[lL][iI][nN][kK]%s+([^>]+)>') do
  local a=M.attrs(attributes)
  if a.rel and a.rel:lower():find('canonical',1,true) then
   facts.source_url=facts.source_url or first_url(base,a.href)
   break
  end
 end
 facts.title=facts.title or M.text(html:match('<[tT][iI][tT][lL][eE][^>]*>(.-)</[tT][iI][tT][lL][eE]>'))
 local heading=html:match('<h[12][^>]-class=[\'"][^\'"]-film%-name[^\'"]*[\'"][^>]*>(.-)</h[12]>')
 facts.title=heading and M.text(heading) or facts.title:gsub('^Watch (.-) %- 9anime$','%1'):gsub(' %- Watch Online Free %- KissAnime$','')
 facts.overview=facts.overview and M.text(facts.overview) or nil
 -- KissAnime's own heading carries the romaji name anime catalogues index by.
 local big=html:match('<[aA]%s+[Cc]lass=["\']bigChar["\'][^>]*>(.-)</[aA]>')
 if big and M.text(big)~='' then facts.title=M.text(big) end
 facts.title=facts.title and M.clean_title(M.text(facts.title)) or ''
 facts.source_url=facts.source_url or base
 return facts
end
function M.parse(html, base, provider, query, details, context)
 local items,seen={},{};local config=provider.config or {};local host=url.parse(base).host
 local named_images,image_count={},0
 for attributes in html:gmatch('<[iI][mM][gG]%s+([^>]+)>') do
  if image_count>=M.LIMIT*4 then break end
  local image=M.attrs(attributes)
  local title=image.alt or image.title
  local address=image_from_attrs(base,image)
  if title and title~='' and address and not named_images[title:lower()] then
   named_images[title:lower()]=address;image_count=image_count+1
  end
 end
 -- KissAnime keeps each card's poster and blurb in an HTML tooltip on the table cell.
 local tooltips={}
 for tip,href in html:gmatch("<td%s+title='([^']*)'>%s*<[aA]%s+href=[\"']([^\"']+)[\"']") do
  local inner=entities(tip)
  local address=M.absolute(base,href)
  if address then
   tooltips[address]={poster=first_url(base,(inner:match('<img[^>]-src="([^"]+)"'))),
    overview=inner:match('<p>(.-)</p>') and M.text(inner:match('<p>(.-)</p>')) or nil}
  end
 end
 local facts=context or M.metadata(html,base)
 local source_id=provider.id
 if details and config.adapter=='kissanime' then
  -- Only the episode table; the sidebar lists unrelated titles.
  html=html:match('<table[^>]-class=["\']listing["\'].-</table>') or html
 end
 local wco_list=details and config.adapter=='wco' and html:find('dark-episode-item',1,true)
 if config.adapter=='9anime' and details then
  local ok,data=pcall(cjson.decode,html)
  if ok and type(data)=='table' and type(data.pages)=='string' then html=data.pages end
  local series=html:match('data%-series=[\'"](%d+)[\'"]')
  if series then return {items={},source_id=source_id,title=facts.title,overview=facts.overview,poster_url=facts.poster_url,
   source_url=facts.source_url,attribution=facts.attribution,
   followup={url=(config.base or base)..'wp-json/9animetv/v1/episodes/'..series..'?active=0'}} end
 end
 if config.adapter=='generic' then
  local streams=M.streams(html,base)
  if facts.playable_url then
   local found=false
   for _,value in ipairs(streams) do if value==facts.playable_url then found=true;break end end
   if not found then table.insert(streams,1,facts.playable_url) end
  end
  local playable=streams[1]
  return {items={{key=base,source_id=source_id,title=facts.title~='' and facts.title or base,url=playable or base,
   resolve=playable and 'direct' or 'webpage',overview=facts.overview,poster_url=facts.poster_url,
   source_url=facts.source_url,attribution=facts.attribution,stream_urls=#streams>0 and streams or nil,is_page=not playable}},page_url=base,
   source_id=source_id,title=facts.title,overview=facts.overview,poster_url=facts.poster_url,source_url=facts.source_url,
   attribution=facts.attribution,has_more=false}
 end
 for attributes,body in html:gmatch('<[aA]%s+([^>]-)>(.-)</[aA]>') do
  local a=M.attrs(attributes);local address=M.absolute(base,a.href)
  local image=M.attrs(body:match('<[iI][mM][gG]%s+([^>]+)>') or '')
   local same=address and url.parse(address).host==host
   local path=address and url.parse(address).path or ''
  -- WCO episode links end with their download-quality badges.
  local title=M.text(body)
  if config.adapter=='wco' then
   local trimmed
   repeat
    trimmed=title
    for _,badge in ipairs({'FullHD','HD','SD'}) do title=title:gsub('%s+'..badge..'$','') end
   until title==trimmed
  end
  if title=='' then title=image.alt or a.title or
   (details and facts.title~='' and facts.title) or (path:match('/([^/]+)$') or ''):gsub('[%-%_]+',' ') end
  local match=same and ((config.adapter=='9anime' and path:match('^/anime/')) or
   (config.adapter=='kissanime' and path:lower():match('^/anime/[^/]+/?$')) or
   (config.adapter=='wco' and (path:match('^/anime/') or path:lower():find('episode',1,true))) or
   config.adapter=='generic' or media_url(address))
  if details and same then
   match=match or path:lower():find('episode',1,true)~=nil
   -- Series cards are not playable episodes.
   if config.adapter=='9anime' then match=path:match('^/watch/')~=nil or path:find('episode',1,true)~=nil end
   -- Inside the episode table every title link is a playable entry (episodes, movies, specials).
   if config.adapter=='kissanime' then match=path:lower():match('^/anime/[^/]+/[^/]+')~=nil end
   if config.adapter=='wco' then match=match or path:lower():find('/watch/',1,true)~=nil end
   if wco_list then match=(a.class or ''):find('dark-episode-item',1,true)~=nil end
   if address==base or address==facts.source_url then match=false end
  end
  -- Sites often link the title before a second link containing its poster.
  -- Deduplication must still let that later card complete the first result.
  if match and seen[address] then
   local existing=seen[address]
   existing.poster_url=existing.poster_url or image_from_attrs(base,image) or named_images[existing.title:lower()]
   existing.overview=existing.overview or a['data-description']
  end
  if match and title~='' and #title<=300 and not seen[address] and #items<(details and M.DETAIL_LIMIT or M.LIMIT) and
    not (config.adapter=='kissanime' and title:lower()=='kissanime') and
    (not query or query=='' or config.adapter~='kissanime' or title:lower():find(query:lower(),1,true)) then
   local lower=path:lower()
   local number=details and tonumber(a['data-number'] or lower:match('episode%-(%d+)') or title:lower():match('episode%s*(%d+)'))
   local season=number and tonumber(lower:match('season%-(%d+)%-episode') or title:lower():match('season%s*(%d+)') or
    (a['data-season'] or ''):match('^s(%d+)')) or nil
   -- Keep a site's episode name ("Episode 1 A Glimpse of the Sun") rather than only its number.
   local name=number and title:gsub('^.-[Ee]pisode%s*0*%d+',''):gsub('^[%s:%-–]+',''):gsub('%s*English%s+[DS]ubbed$','') or ''
   if #name>120 or name:lower():find('episode',1,true) or not name:find('%a') then name='' end
   local tip=tooltips[address] or {}
   local is_series=not details and (config.adapter=='9anime' or config.adapter=='kissanime' or
    (config.adapter=='wco' and path:match('^/anime/'))) and not path:lower():find('episode',1,true)
   local own_facts=details or facts.source_url==address
   local direct=media_url(address) and address or nil
   items[#items+1]={key=address,source_id=source_id,title=number and ('Episode '..number..(name~='' and (': '..name) or '')) or title,url=direct or address,resolve=direct and 'direct' or 'webpage',
    poster_url=(details and facts.poster_url) or image_from_attrs(base,image) or tip.poster or named_images[title:lower()] or (own_facts and facts.poster_url or nil),
    overview=own_facts and facts.overview or a['data-description'] or tip.overview,page_url=address,source_url=details and (facts.source_url or address) or address,
    attribution=facts.attribution,stream_urls=direct and {direct} or nil,
    kind=number and 'episode' or (is_series and 'series' or 'page'),
    is_page=not direct,is_series=is_series or false,
    show=number and facts.title or nil,season=number and (season or 1) or nil,episode=number}
   seen[address]=items[#items]
  end
 end
 if details then
  -- A title page with one unnumbered entry is a film; name it after the title, not the link text.
  if #items==1 and not items[1].episode and facts.title~='' then items[1].title=facts.title end
  table.sort(items,function(a,b)
   if (a.season or 0)~=(b.season or 0) then return (a.season or 0)<(b.season or 0) end
   return (a.episode or 0)<(b.episode or 0)
  end)
 end
 return {items=items,source_id=source_id,title=facts.title,overview=facts.overview,poster_url=facts.poster_url,source_url=facts.source_url,
  attribution=facts.attribution,page_url=base,
  search_mode=config.adapter=='kissanime' and 'page' or 'site',has_more=#items>0 and not details,truncated=#items>=(details and M.DETAIL_LIMIT or M.LIMIT)}
end
function M.embed(html,base)
 local ok,data=pcall(cjson.decode,html)
 if ok and type(data)=='table' and type(data.html)=='string' then html=data.html end
 if url.parse(base).host=='9anime.or.at' then
  local id=html:match('episodeId%s*:%s*(%d+)')
  if id then return 'https://9anime.or.at/ajax/episode/servers?id='..id end
 end
 local encoded=html:match('data%-embed=[\'"]([%w+/=]+)[\'"]')
 if encoded then
  local decoded=require('mime').unb64(encoded)
  local address=M.absolute(base,decoded)
  if address then return address end
 end
 for tag in html:gmatch('<[iI][fF][rR][aA][mM][eE]%s+([^>]+)>') do
  local attrs=M.attrs(tag);local address=M.absolute(base,attrs.src or attrs['data-src'])
  if address then return address end
 end
end
--- Other server pages a watch page offers for the same episode (KissAnime's server menu).
function M.servers(html, address)
 local out={}
 local menu=type(html)=='string' and html:match('<select[^>]-id=["\']selectServer["\'][^>]*>(.-)</select>')
 if not menu then return out end
 for tag in menu:gmatch('<option%s+([^>]+)>') do
  local attrs=M.attrs(tag)
  local target=M.absolute(address,attrs.value)
  if target and target~=address and not tag:find('selected',1,true) and url.parse(target).host==url.parse(address).host and #out<8 then
   out[#out+1]=target
  end
 end
 return out
end
--- Why a site is paywalling a video, or nil.
function M.restricted(html)
 if type(html)=='string' and html:find('This Video Is for Premium Users',1,true) then
  return 'This website only offers this video to its premium members.'
 end
end
function M.unavailable(html)
 local text=M.text(html):lower()
 local heading=M.text(html:match('<h[123][^>]*>(.-)</h[123]>')):lower()
 return heading=='video not available' or text:match('^video not available') or
  heading:find('not available yet',1,true) or
  (text:find("we can't find the file you are looking for",1,true) and text:find('error code: 410',1,true))
end
function M.streams(html, base)
 local out,seen={},{}
 local function add(value)
  local v=M.absolute(base,value)
  if v and not seen[v] then seen[v]=true;out[#out+1]=v end
 end
 for tag in html:gmatch('<[mM][eE][tT][aA]%s+([^>]+)>') do
  local a=M.attrs(tag)
  if a.property=='og:video:url' or a.property=='og:video:secure_url' or a.property=='og:video' then
   local address=first_url(base,a.content)
   if media_url(address) then add(address) end
  end
 end
 for tag in html:gmatch('<[vV][iI][dD][eE][oO]%s+([^>]+)>') do local a=M.attrs(tag);add(a.src or a['data-src']) end
 for tag in html:gmatch('<[sS][oO][uU][rR][cC][eE]%s+([^>]+)>') do local a=M.attrs(tag);add(a.src or a['data-src']) end
 for body in html:gmatch('<script[^>]-type=[\'"]application/ld%+json[\'"][^>]*>(.-)</script>') do
  local ok,data=pcall(cjson.decode,body)
  local entries=ok and type(data)=='table' and (data['@graph'] or data)
  if type(entries)~='table' then entries={} end
  if entries.contentUrl or entries.url then entries={entries} end
  for _,item in ipairs(entries) do
   if type(item)=='table' then add(item.contentUrl) end
  end
 end
 return out
end
function M.stream(html, base)
 return megaplay_playlist(html,base) or M.streams(html,base)[1]
end
local function same_site(a, b)
 local x,y=url.parse(a or '').host,url.parse(b or '').host
 if not x or not y then return false end
 local function root(h) return h:lower():match('([^.]+%.[^.]+)$') end
 return root(x)==root(y)
end
--- One step of resolving a watch page: a stream to play, the next page to fetch, or nil.
-- @tparam string text the fetched body
-- @tparam string address where it came from
-- @tparam[opt] string referer the page that led here
-- @treturn table|nil `{stream=, headers=}` or `{url=, headers=}`
function M.next(text, address, referer)
 text=type(text)=='string' and text or ''
 -- WCO's getvidlink answer: a CDN host and an encrypted video id per quality.
 local ok,data=pcall(cjson.decode,text)
 if ok and type(data)=='table' and type(data.server)=='string' and type(data.enc)=='string' then
  local server=M.absolute(address,data.server)
  local id=(type(data.fhd)=='string' and data.fhd~='' and data.fhd) or (type(data.hd)=='string' and data.hd~='' and data.hd) or data.enc
  if server and same_site(server,address) and id~='' and not id:find('[^%w%-_=]') then
   -- A browser's cross-origin video request carries only the player page's origin.
   local origin=(referer or address):match('^(https?://[^/]+)')..'/'
   return {stream=server:gsub('/+$','')..'/getvid?evid='..id,headers={'Referer: '..origin}}
  end
  return nil
 end
 local vidlink=text:match('getJSON%(%s*["\']([^"\']*getvidlink%.php[^"\']*)["\']')
 if vidlink then
  local target=M.absolute(address,vidlink)
  if target and same_site(target,address) then
   return {url=target,headers={Referer=address,['X-Requested-With']='XMLHttpRequest'},referer=address}
  end
 end
 local stream=M.stream(text,address)
 if stream then return {stream=stream,headers={'Referer: '..address}} end
 -- The WCO embed shell forwards its own query string to the real player page.
 local shell=text:match('var%s+base%s*=%s*["\'](https?://[^"\']+%.php)["\']')
 local query=address:match('(%?.*)$')
 if shell and query and same_site(shell,address) then
  return {url=shell..query,headers={Referer=address}}
 end
 local embed=M.embed(M.unobfuscate(text),address) or M.embed(text,address)
 if embed and embed~=address then return {url=embed,headers={Referer=address}} end
end
return M
