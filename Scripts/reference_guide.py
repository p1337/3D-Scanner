"""Generate the printable, German-language guide for Referenz.3mf."""
import sys
import math
from pathlib import Path
from reportlab.pdfgen.canvas import Canvas
from reportlab.lib.units import mm
from reportlab.lib.pagesizes import A4
from reportlab.lib.colors import HexColor
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont

out = Path(sys.argv[1])
fonts = Path(sys.argv[2]) if len(sys.argv)>2 else Path('/usr/share/fonts/truetype/dejavu')
for label, suffix in [('R',''),('B','-Bold')]:
    pdfmetrics.registerFont(TTFont(label, str(fonts/('DejaVuSans'+suffix+'.ttf'))))
w,h=A4
c=Canvas(str(out),pagesize=A4,invariant=True)
c.setTitle('RaumScan · Drei Referenzkugeln')
c.setAuthor('RaumScan')
navy='#10232C'
faint='#D6E4E7'
gray='#405966'
mint='#066856'
white='#FFFFFF'
orange='#F79B40'
green='#58E0BB'
pink='#F075AB'


def text(x,y,value,size=10,b=False,color=navy,align='left'):
    f='B' if b else 'R'
    length=pdfmetrics.stringWidth(value,f,size)
    assert length < w-36, (value,length)
    left=x if align=='left' else (x-length/2 if align=='center' else x-length)
    assert left>=15 and left+length<=w-15, (value,left,length)
    c.setFont(f,size)
    c.setFillColor(HexColor(color))
    c.drawString(left,y,value)


def line(x,y,a,b,color=gray,s=1):
    c.setStrokeColor(HexColor(color))
    c.setLineWidth(s)
    c.line(x,y,a,b)


def rect(x,y,width,height,r,color):
    c.setFillColor(HexColor(color))
    c.roundRect(x,y,width,height,r,stroke=0,fill=1)


def mark(x,y,key,color):
    c.setFillColor(HexColor(color))
    c.circle(x,y,13,stroke=0,fill=1)
    text(x,y-4,key,11,True,navy,'center')


def page(n, title, lead):
    rect(38,h-51,10,10,5,mint)
    text(55,h-51,'RaumScan',13,True)
    text(w-38,h-50,f'MASSSTAB    /    0{n}',9,True,mint,'right')
    line(38,h-65,w-38,h-65,faint)
    text(38,h-104,title,24,True)
    text(38,h-125,lead,11,False,gray)
    line(38,52,w-38,52,faint)
    text(38,32,'RaumScan   /   100 mm Referenzkugel',9,True,mint)
    text(w-38,32,'p1337.github.io/3D-Scanner',9,False,gray,'right')
    c.linkURL('https://p1337.github.io/3D-Scanner/#kugeln',(w-200,22,w-36,46),relative=0)


page(1,'Mit drei Kugeln den Maßstab prüfen','Erst am Übungsprojekt ausprobieren, dann den eigenen Aufbau vermessen.')
rect(38,488,w-76,206,18,navy)
a=(126,529)
b=(309,529)
d=(126,666.25)
for x,y in [(a,b),(a,d),(d,b)]:
    line(*x,*y,'#90A8AE',1.25)
line(126,545,142,545,'#90A8AE',1)
line(142,545,142,529,'#90A8AE',1)
for p,k,col in [(a,'A',orange),(b,'B',green),(d,'C',pink)]:
    mark(*p,k,col)
text(217,506,'800 mm',10,True,white,'center')
text(111,595,'600 mm',10,True,white,'right')
text(241,616,'1.000 mm',10,True,white,'center')
text(353,651,'So trägst du es ein',12,True,white)
for i,(k,num) in enumerate([('A – B','800'),('A – C','600'),('B – C','1000')]):
    y=616-i*28
    line(353,y-9,w-60,y-9,'#354F58',.7)
    text(353,y,k,11,False,white)
    text(w-60,y,num+' mm',11,True,green,'right')
text(353,518,'Abstand von Mitte zu Mitte',9,False,'#C8DCE2')

def block(n,y,title,rows):
    rect(38,y-4,25,25,8,'#DCF7EF')
    text(50.5,y+4,str(n),11,True,mint,'center')
    text(76,y+2,title,13,True)
    for i,row in enumerate(rows):
        text(76,y-21-i*15.3,row,10.2,False,gray)


block(1,449,'Die Messung am iPhone üben',[
    'Öffne „Kugeln.raumscan“. Wähle im Editor „Maßstab prüfen“, „3 Referenzen“',
    'und „Kugelmitten“. Trage 100 mm als Durchmesser ein. Tippe jeweils vorne',
    'mittig auf Orange, Mint und Rosa. Gib die drei Abstände aus der Skizze ein.',
    'Für diese simulierte Geometrie liegt der erwartete Faktor bei 1,000.'])
block(2,340,'Eine Platte pro Kugel drucken',[
    'Drucke „Referenz.3mf“ dreimal bei 100 % mit mattem, hellem Filament.',
    'Die beiden Hälften liegen mit der flachen Seite auf dem Druckbett. Der Stift',
    'richtet sie aus. Prüfe die Passung zuerst trocken. Entferne überstehende',
    'Ränder und verklebe dann die planen Flächen mit geeignetem Klebstoff.'])
block(3,231,'Die echten Abstände messen',[
    'Stelle die Kugeln an drei festen Stellen auf. Die Skizze ist ein Beispiel.',
    'Miss Durchmesser und Mittenabstände nach. Bei gleich hohen Mittelpunkten',
    'kannst du den freien Abstand zwischen zwei Kugeln entlang der Verbindung',
    'ihrer Mittelpunkte messen und einen Kugeldurchmesser addieren.'])
block(4,122,'Den Scan kontrollieren',[
    'Scanne aus mehreren Richtungen. Gib die gemessenen Werte ein und prüfe',
    'den Restfehler. „Kalibrierte Kopie“ skaliert alle Achsen um den Startpunkt.',
    'Eine gleichmäßige Skalierung korrigiert keine örtlichen Verformungen.'])
c.showPage()
page(2,'Passt die gedruckte Kugel?','Drucke diese Seite auf A4 in tatsächlicher Größe. Prüfe zuerst die Kontrolllinie.')
x=w/2
y=535
R=50*mm
foot=y-64*mm
p=c.beginPath()
p.moveTo(x+30*mm,y-40*mm)
for i in range(1,361):
    angle=-math.asin(.8)+(math.pi+2*math.asin(.8))*i/360
    p.lineTo(x+R*math.cos(angle),y+R*math.sin(angle))
for a,b in [(-20,-50),(-32,-62),(-32,-64),(32,-64),(32,-62),(20,-50)]:
    p.lineTo(x+a*mm,y+b*mm)
p.close()
c.setLineWidth(.9)
c.setStrokeColor(HexColor(navy))
c.setFillColor(HexColor('#FAFCFC'))
c.drawPath(p,fill=1,stroke=1)
c.setDash(4,3)
line(x-R-10,y,x+R+10,y,mint,.8)
line(x,y+R+9,x,foot-10,mint,.8)
c.setDash()
line(x-6,y,x+6,y,mint,1.8)
line(x,y-6,x,y+6,mint,1.8)
text(x-12,y+13,'Ø 100 mm',11,True,mint,'right')
text(x+12,y-19,'Klebefuge',9,False,gray)
for x1,y1,x2,y2,title,dx in [(x+R+34,y,x+R+34,foot,'64 mm',7),(x-R-35,y+R,x-R-35,foot,'114 mm',-8)]:
    line(x1,y1,x2,y2)
    for yy in (y1,y2):
        line(x1-6,yy,x1+6,yy)
    text(x1+dx,(y1+y2)/2-3,title,10,True,navy,'left' if dx>0 else 'right')
for side in [-1,1]:
    a=x+side*32*mm
    line(a,foot-18,a,foot-32)
line(x-32*mm,foot-24,x+32*mm,foot-24)
text(x,foot-41,'Sockel 64 mm',10,True,navy,'center')
text(38,270,'Kontrolllinie für den Papierausdruck',13,True)
text(38,249,'Miss zwischen den beiden langen Endstrichen. Der Abstand muss 100 mm betragen.',10,False,gray)
text(38,233,'Bei abweichender Länge die Druckoption „An Seite anpassen“ ausschalten.',10,False,gray)
line(x-R,198,x+R,198,mint,1.2)
for i in range(101):
    j=x-R+i*mm
    tick=14 if i%10==0 else (9 if i%5==0 else 4)
    line(j,198,j,198-tick,mint,.7)
    if i%10==0:
        text(j,170,str(i),8,True,mint,'center')
rect(38,73,w-76,70,12,'#EAFAF6')
text(52,119,'Die Mitte liegt genau auf der Klebefuge.',11,True,mint)
text(52,99,'Die Zeichnung zeigt das Sollmaß. Miss den fertigen Druck mit einem Messschieber.',10,False,gray)
text(52,84,'Für die App zählt der tatsächliche Durchmesser. Alle drei Kugeln sollten gleich groß sein.',10,False,gray)
c.showPage()
c.save()
