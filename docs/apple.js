"use strict";
// No requests, analytics, persistent storage, third-party scripts or server processing.
// The browser supplies all cryptographic operations. DER only serializes the standard
// PKCS#10 request and PBES2-encrypted PKCS#8 export read by OpenSSL on the macOS runner.
(() => {
  const ui = id => document.getElementById(id);
  const local = window.crypto;
  const ascii = s => new TextEncoder().encode(s);
  function join(...parts) {
    const bytes = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
    let offset = 0;
    for (const part of parts) { bytes.set(part, offset); offset += part.length; }
    return bytes;
  }
  function der(tag, ...parts) {
    const value = join(...parts);
    const n = value.length;
    if (n > 65535) throw new Error("DER size");
    const length = n < 128 ? [n] : n < 256 ? [129,n] : [130,n >>> 8,n & 255];
    return join([tag], length, value);
  }
  const seq = (...values) => der(0x30, ...values);
  const algo = oid => seq(der(6,oid),der(5));
  const rsa = [42,134,72,134,247,13];
  const base64 = bytes => {
    let binary = "";
    for (const b of bytes) binary += String.fromCharCode(b);
    return btoa(binary);
  };
  function download(id, name, data) {
    const link = ui(id);
    link.href = URL.createObjectURL(new Blob([data], {type:"application/octet-stream"}));
    link.download = name;
  }
  async function generate(email, password) {
    const algorithm = "RSASSA-PKCS1-v1_5";
    const subtle = local.subtle;
    const pair = await subtle.generateKey({
      name: algorithm, hash:"SHA-256", modulusLength:2048, publicExponent: new Uint8Array([1,0,1])
    },true,["sign","verify"]);
    const spki = new Uint8Array(await subtle.exportKey("spki",pair.publicKey));
    const subject = seq(
      der(49,seq(der(6,[85,4,3]),der(12,ascii("RaumScan Distribution")))),
      der(49,seq(der(6,[...rsa,1,9,1]),der(22,ascii(email))))
    );
    const body = seq(der(2,[0]),subject,spki,der(160));
    const signature = new Uint8Array(await subtle.sign(algorithm,pair.privateKey,body));
    if (!await subtle.verify(algorithm,pair.publicKey,signature,body)) throw new Error("CSR");
    const request = seq(body,algo([...rsa,1,1,11]),der(3,[0],signature));
    const pem = "-----BEGIN CERTIFICATE REQUEST-----\n"+
       base64(request).match(/.{1,64}/g).join("\n")+"\n-----END CERTIFICATE REQUEST-----\n";
    const salt = local.getRandomValues(new Uint8Array(16));
    const iv = local.getRandomValues(new Uint8Array(16));
    const material = await subtle.importKey("raw",ascii(password),"PBKDF2",false,["deriveKey"]);
    const wrapping = await subtle.deriveKey({name:"PBKDF2",salt,iterations:600000,hash:"SHA-256"},
      material,{name:"AES-CBC",length:256},false,["wrapKey"]);
    const key = new Uint8Array(await subtle.wrapKey("pkcs8",pair.privateKey,wrapping,{name:"AES-CBC",iv}));
    const kdf = seq(der(6,[...rsa,1,5,12]),
      seq(der(4,salt),der(2,[9,39,192]),algo([...rsa,2,9])));
    const encryption = seq(der(6,[96,134,72,1,101,3,4,1,42]),der(4,iv));
    const encrypted = seq(seq(der(6,[...rsa,1,5,13]),seq(kdf,encryption)),der(4,key));
    return {encrypted,pem,spki};
  }
  let encryptedValue="", profileValue="", expected;
  ui("create").onclick = async () => {
    const password=ui("password").value, email=ui("mail").value.trim();
    const note=ui("note");
    if (!window.isSecureContext || !local.subtle) { note.textContent="In Safari über HTTPS öffnen."; return; }
    if (!ui("mail").checkValidity() || !/^[!-~]{3,128}$/.test(email)) { note.textContent="E-Mail-Adresse prüfen."; return; }
    if (!/^[!-~]{16,96}$/.test(password) || password!==ui("again").value) {
      note.textContent="Beide Passwörter müssen übereinstimmen und 16 bis 96 Zeichen ohne Umlaute oder Leerzeichen enthalten."; return;
    }
    ui("create").disabled=true;
    note.textContent="Anfrage wird lokal erstellt …";
    try {
      const {encrypted,pem,spki} = await generate(email,password);
      const suffix = Date.now().toString(36);
      expected=spki;
      encryptedValue=base64(encrypted);
      download("key","RaumScan-"+suffix+".p8.enc",encrypted);
      download("csr","RaumScan-"+suffix+".certSigningRequest",pem);
      ui("created").hidden=false;
      ui("recover").hidden=true;
      ui("password").value=ui("again").value=ui("mail").value="";
      ui("setup").hidden=true;
      ui("created").scrollIntoView();
    } catch {
      note.textContent="Safari konnte den Schlüssel nicht erzeugen. Bitte im aktuellen Safari öffnen.";
      ui("create").disabled=false;
    }
  };
  async function copy(button,value) {
    if (!value) return;
    try {
      await navigator.clipboard.writeText(value);
      button.textContent="Kopiert · Jetzt bei GitHub einfügen";
      button.classList.add("filled");
    } catch { button.textContent="Kopieren fehlgeschlagen · In Safari erneut versuchen"; }
  }
  ui("copy").onclick=()=>copy(ui("copy"),encryptedValue);
  ui("copyProfile").onclick=()=>copy(ui("copyProfile"),profileValue);
  ui("recopy").onclick=()=>copy(ui("recopy"),encryptedValue);
  const contains=(buffer,pattern)=>{
    for(let i=0;i<=buffer.length-pattern.length;i++) {
      if(buffer[i]===pattern[0] && pattern.every((b,j)=>b===buffer[i+j])) return true;
    }
    return false;
  };
  ui("import").onchange=async e=>{
    ui("recopy").hidden=true;
    const f=e.target.files[0];
    if(!f || f.size>4096 || !f.name.toLowerCase().endsWith(".p8.enc"))return;
    const data=new Uint8Array(await f.arrayBuffer());
    if(!contains(data,der(6,[...rsa,1,5,13])))return;
    encryptedValue=base64(data);
    ui("recopy").hidden=false;
    ui("setup").hidden=true;
  };
  ui("profile").onchange=async e=>{
    ui("copyProfile").hidden=true;
    profileValue="";
    const f=e.target.files[0];
    const check=ui("check");
    if(!f || f.size>36000 || !f.name.toLowerCase().endsWith(".mobileprovision")){
      check.textContent="Bitte das kleine Ad-hoc-Profil mit der Endung .mobileprovision wählen.";return;
    }
    const data=new Uint8Array(await f.arrayBuffer());
    if(!contains(data,ascii("89B3TGN3YC.de.p1337.raumscan")) || !contains(data,ascii("<key>ProvisionedDevices</key>"))) {
      check.textContent="App-ID oder Geräteliste fehlt. Bitte Ad Hoc für RaumScan wählen.";return;
    }
    if(expected) {
      const xml = new TextDecoder().decode(data);
      const block = xml.match(/<key>DeveloperCertificates<\/key>\s*<array>([\s\S]*?)<\/array>/);
      const certs = (block && block[1].match(/<data>[\s\S]*?<\/data>/g)) || [];
      const match = certs.some(cert=>contains(Uint8Array.from(atob(cert.replace(/<\/?data>|\s/g,"")),c=>c.charCodeAt(0)),expected));
      if(!match){check.textContent="Dieses Profil gehört nicht zur eben erstellten Anfrage. Neues Zertifikat auswählen.";return;}
    }
    profileValue=base64(data);
    check.textContent=expected ? "App-ID und öffentlicher Schlüssel passen." : "App-ID gefunden. Der Signierlauf prüft den Schlüssel.";
    ui("copyProfile").hidden=false;
    ui("copyProfile").classList.remove("filled");
    ui("copyProfile").textContent="Neuen Profilwert kopieren";
  };
})();
