"""Offline verification primitive; caller must supply trusted Firebase signing key.
Not wired to HTTP or database sessions. Revocation and key retrieval are external.
"""
import jwt

def verify_actor(token: str, project: str, trusted_key: str) -> str:
    if not project or not trusted_key:
        raise ValueError('trusted project and signing key required')
    claims = jwt.decode(token, trusted_key, algorithms=['RS256'], audience=project,
                        issuer=f'https://securetoken.google.com/{project}',
                        options={'require':['exp','iat','sub','aud','iss','auth_time']})
    sub = claims['sub']
    if not isinstance(sub,str) or not sub or len(sub)>128:
        raise ValueError('invalid subject')
    import time
    auth_time=claims['auth_time']
    if type(auth_time) is not int or auth_time<0 or auth_time>time.time():
        raise ValueError('invalid authentication time')
    return sub
