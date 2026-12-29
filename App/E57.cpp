#include "E57.h"
#include <algorithm>
#include <cstring>
#include <fstream>
#include <vector>
#include <sstream>
#include <iomanip>

// ASTM E57 1.0, single unorganized scan. Logical offsets skip page checksums.
using Bytes = std::vector<uint8_t>;
static uint64_t physical(size_t n) { return n + 4*(n/1020); }
static void put(Bytes& b, size_t pos, uint64_t v, int width=8) {
    for(int i=0;i<width;i++) b[pos+i]=uint8_t(v>>(8*i));
}
static uint32_t checksum(const uint8_t *p) {
    uint32_t c=0xffffffff;
    for(int i=0;i<1020;i++) {
        c^=p[i];
        for(int j=0;j<8;j++) c=(c>>1)^((c&1)?0x82f63b78u:0);
    }
    return ~c;
}
int writeE57(const char *path,const float *xyz,const uint8_t *rgb,int n,
             const char *fileID,const char *scanID) {
    if(n<=0 || n>750000) return 0;
    Bytes b(80);
    memcpy(b.data(),"ASTM-E57",8);
    b[8]=1;
    put(b,40,1024);
    b[48]=1;
    put(b,64,80);
    float low[3], high[3];
    std::copy(xyz,xyz+3,low);
    std::copy(xyz,xyz+3,high);
    for(int i=0;i<n;i+=4096) {
        int count=std::min(n-i,4096);
        size_t pos=b.size(), len=(18+15*count+3)&~3;
        b.resize(pos+len);
        b[pos]=1;
        put(b,pos+2,len-1,2);
        b[pos+4]=6;
        size_t cursor=pos+18;
        for(int a=0;a<6;a++) {
            put(b,pos+6+2*a,count*(a<3?4:1),2);
            for(int j=i;j<i+count;j++) {
                if(a<3) {
                    float f=xyz[3*j+a];
                    low[a]=std::min(low[a],f);
                    high[a]=std::max(high[a],f);
                    uint32_t bits;
                    memcpy(&bits,&f,4);
                    put(b,cursor,bits,4);
                    cursor+=4;
                } else b[cursor++]=rgb[3*j+a-3];
            }
        }
    }
    size_t index=b.size();
    put(b,72,physical(index));
    b.resize(index+32);
    b[index+2]=31;
    b[index+4]=1;
    put(b,index+24,80);
    put(b,56,b.size()-48);
    put(b,24,physical(b.size()));
    std::ostringstream x;
    x<<std::setprecision(9)<<R"(<?xml version="1.0" encoding="UTF-8"?>
<e57Root type="Structure" xmlns="http://www.astm.org/COMMIT/E57/2010-e57-v1.0">
<formatName type="String">ASTM E57 3D Imaging Data File</formatName>
<guid type="String">{)"<<fileID<<R"(}</guid>
<versionMajor type="Integer">1</versionMajor><versionMinor type="Integer">0</versionMinor>
<data3D type="Vector" allowHeterogeneousChildren="1"><vectorChild type="Structure">
<guid type="String">{)"<<scanID<<R"(}</guid><name type="String">RaumScan</name>
<cartesianBounds type="Structure">)";
    for(int i=0;i<3;i++) {
        char c="xyz"[i];
        x<<"<"<<c<<"Minimum type=\"Float\">"<<low[i]<<"</"<<c<<"Minimum>"
         <<"<"<<c<<"Maximum type=\"Float\">"<<high[i]<<"</"<<c<<"Maximum>";
    }
    x<<"</cartesianBounds><colorLimits type=\"Structure\">";
    for(auto c:{"Red","Green","Blue"})
        x<<"<color"<<c<<"Minimum type=\"Integer\"/><color"<<c<<"Maximum type=\"Integer\">255</color"<<c<<"Maximum>";
    x<<R"(</colorLimits><points type="CompressedVector" fileOffset="48" recordCount=")"<<n<<R"(">
<prototype type="Structure">
<cartesianX type="Float" precision="single"/><cartesianY type="Float" precision="single"/><cartesianZ type="Float" precision="single"/>
<colorRed type="Integer" minimum="0" maximum="255"/><colorGreen type="Integer" minimum="0" maximum="255"/><colorBlue type="Integer" minimum="0" maximum="255"/>
</prototype><codecs type="Vector" allowHeterogeneousChildren="1"/></points>
</vectorChild></data3D><images2D type="Vector" allowHeterogeneousChildren="1"/></e57Root>)";
    auto xml=x.str();
    while(xml.size()%4) xml+=' ';
    put(b,32,xml.size());
    b.insert(b.end(),xml.begin(),xml.end());
    b.resize(((b.size()+1019)/1020)*1020);
    put(b,16,physical(b.size()));
    std::ofstream out(path,std::ios::binary);
    for(size_t off=0;off<b.size();off+=1020) {
        out.write(reinterpret_cast<const char*>(b.data()+off),1020);
        auto crc=checksum(b.data()+off);
        for(int shift=24;shift>=0;shift-=8) out.put(char(crc>>shift));
    }
    out.close();
    return out.good();
}
