from html.parser import HTMLParser
import re
import sys
from urllib.parse import urlsplit, parse_qs, unquote

photo="/images/cms/buzud-hero-company.jpg"
slogan="One earth, One business."
void={"area","base","br","col","embed","hr","img","input","link","meta","param","source","track","wbr"}
class FirstScreen(HTMLParser):
    def __init__(self):
        super().__init__()
        self.stack=[]
        self.opening=False
        self.cue=False
        self.stores=False
        self.stores_pending=False
        self.headings=[]
        self.primary=[]
        self.images=set()
        self.links=set()
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        markers=set()
        if a.get("data-portal-act")=="01": markers.add("hero")
        if "data-portal-opening" in a:
            markers.add("opening")
            self.opening=True
        if "data-portal-stores" in a:
            markers.add("stores")
            self.stores=True
            self.stores_pending="data-stores-pending" in a
        if a.get("id")=="portal-store-links": markers.add("links")
        if a.get("aria-hidden")=="true": markers.add("hidden")
        self.cue |= tag=="button" and "data-store-cue" in a
        if tag=="h1": markers.add("heading")
        parents={m for _,marks in self.stack for m in marks}
        here=parents|markers
        if tag=="h1" and "hero" in here and "opening" not in here:
            self.headings.append([])
        if tag=="a" and "links" in here: self.links.add(a.get("href","").rstrip("/"))
        if tag in ("img","source") and "hero" in here:
            sources=[a.get("src","")]+[v.strip().split()[0] for v in a.get("srcset","").split(",") if v.strip()]
            for src in sources:
                url=urlsplit(src)
                self.images.add(parse_qs(url.query).get("url",[unquote(url.path)])[0])
        if tag not in void:self.stack.append((tag,markers))
    def handle_startendtag(self,tag,attrs):
        self.handle_starttag(tag,attrs)
        if tag not in void:self.handle_endtag(tag)
    def handle_endtag(self,tag):
        if tag in void:return
        for idx in range(len(self.stack)-1,-1,-1):
            if self.stack[idx][0]==tag:
                del self.stack[idx:]
                break
    def handle_data(self,value):
        marks={m for _,ms in self.stack for m in ms}
        if "hero" in marks and not marks.intersection({"opening","stores","hidden"}):
            self.primary.append(value)
            if "heading" in marks and self.headings:self.headings[-1].append(value)
p=FirstScreen()
html=sys.stdin.read()
p.feed(html)
def normalize(value): return re.sub(r"\s+", " ", value).strip()
assert len(p.headings)==1 and normalize("".join(p.headings[0]))==slogan, "Expected exactly one approved hero heading"
assert normalize("".join(p.primary))==slogan, "Unexpected introductory content besides the slogan"
assert p.opening and p.cue and p.stores and p.stores_pending, "Expected opening and initially folded first-scroll controls"
assert {"https://medical-sg.com","https://home-sg.com"}<=p.links, "Missing store destination links"
assert photo in p.images, "Missing original planet artwork in the first chapter"
print("Verified planet, sole slogan, opening and both first-scroll destinations in",sys.argv[1],flush=True)

class Account(HTMLParser):
    def __init__(self):
        super().__init__()
        self.inside=False
        self.label=False
        self.heading=[]
        self.headings=0
        self.hrefs=[]
        self.text=[]
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=="section" and a.get("data-portal-act")=="04":
            self.inside=True
            assert a.get("aria-labelledby")=="portal-act-04-title"
        if self.inside and tag=="h2":
            self.headings+=1
            assert a.get("id")=="portal-act-04-title" and "portal-eyebrow" in a.get("class","").split()
            self.label=True
        if self.inside and tag=="a": self.hrefs.append(a.get("href",""))
    def handle_endtag(self,tag):
        if tag=="section": self.inside=False
        elif tag=="h2": self.label=False
    def handle_data(self,s):
        if self.inside:self.text.append(s)
        if self.label:self.heading.append(s)
a=Account()
a.feed(html)
assert a.headings==1 and normalize("".join(a.heading))=="04 / ACCOUNT & SUPPORT", "Section label mismatch"
txt=normalize(" ".join(a.text))
assert all(s not in txt for s in ("585 North Bridge", "Singapore 188770", "Membership, orders and service in one place","会员、订单与服务，集中在一处"))
expected={"/"+sys.argv[1]+path for path in ("/profile/login/","/profile/my-orders/","/customer-service/services/delivery/","/customer-service/warranty-registration/","/customer-service/contact-us/#stores")}
expected.add("mailto:customerservice@chungyip.com")
assert set(a.hrefs)==expected and "customerservice@chungyip.com" in txt, "Account, support or email link mismatch"
print("Verified small 04 heading, six destinations and removal of the address and previous headline in",sys.argv[1])
