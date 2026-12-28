#version 330 core
uniform vec2 resolution;
uniform float t;
uniform sampler2D noiseMap;
out vec4 frag;
float noise(vec2 p){return texture(noiseMap,p/256.).r;}
void main(){
    vec2 uv=vec2(gl_FragCoord.x/resolution.x,1.-gl_FragCoord.y/resolution.y);
    vec2 p=uv*vec2(resolution.x/resolution.y,1.);
    float slow=t*.048;
    float a=noise(4.*p+vec2(slow,.0));
    float b=noise(9.*p+vec2(a,-slow));
    float d=length((uv-vec2(.12,-.10))*vec2(.82,.80));
    float light=clamp(.96-1.04*d+.22*(a-.5)+.11*(b-.5),.0,1.);
    vec3 sea=mix(vec3(.023,.112,.235),vec3(.026,.337,.482),smoothstep(0.,.62,light));
    sea=mix(sea,vec3(.16,.705,.76),smoothstep(.45,1.,light));
    vec2 w=p*vec2(36.,143.)+vec2(b,3.*a+.6*b);
    float f=noise(w+vec2(t*.31,-t*.47));
    float g=noise(w*1.7+vec2(-t*.36,t*.27));
    float q=noise(w*vec2(2.1,3.4)+t*.35);
    float ripple=(f*.54+g*.33+q*.13);
    sea+=vec3(.065,.132,.146)*(ripple-.5)*(.55+light);
    float shine=smoothstep(.79,.97,ripple)*smoothstep(.12,.77,light+.20*b);
    sea+=vec3(.58,.89,1.)*shine;
    sea+=vec3(.012,.029,.036)*sin((uv.x+.25*uv.y+.035*b)*23.+slow)*light;
    sea+=.012*(texelFetch(noiseMap,ivec2(gl_FragCoord.xy)%256,0).r-.5);
    frag=vec4(sea,1.);
}
